# UI 15 · Defer first-launch permission prompts: detailed implementation plan

**Track:** UI  **Order:** 15  **Status:** Done* (2026-06-28; user live pass pending)  **Depends on:** U12 (the `NoticeCenter` + `.permission` notice model it extends, shipped), U13 (the Permissions settings pane + the `openSettings(to:)` / `SettingsSection.selectionDefaultsKey` deep-link seam it lands on, shipped), feature-07 (the `PasteboardAccess` reflection + the `.deny` short-circuit it builds beside, shipped), feature-16 (the `AppLog` shim it writes two lines to, shipped), plus the shipped seams `ScreenRecordingDetector`, `AccessibilityPermission`, `FolderAccess`.
**Companion to:** `docs/plan/ui-15-defer-launch-permission-prompts.md` (scope + done-criteria).

This expands the ui-15 light plan into a build-ready plan against HEAD (`943de24`). ui-15 is a launch-behaviour fix: CopyNest must come up into a usable menu-bar state and pop NO macOS permission dialog on first start. Today two paths trip a system prompt on or just after `applicationDidFinishLaunching`: the screen-recording detector probes the window list at launch, and the capture path reads pasteboard contents while the per-app access choice is still `.ask`. ui-15 makes both dormant until granted: it preflights screen recording (no prompt) and defers the detector to first panel open, and it stops the capture path from reading contents under `.ask`, surfacing an in-app permission notice (ui-12) that deep-links to the Permissions pane (ui-13) instead. The user grants on their own terms; nothing is demanded at launch. No new entitlement, no new TCC permission.

One sentence frames it: **the capture coordinator gains a `.ask` defer gate (read nothing, post `clipboardAccessNeeded`, skip as a new content-free `.accessUndecided`) plus an edge-triggered resolve seam; the screen-recording detector gains an injectable preflight that gates `start()` and moves off the launch path to first panel open (posting `screenRecordingNeeded` when ungranted); two new `.permission` NoticeKinds carry the in-app asks and deep-link to ui-13; and the dead `OnboardingView` is deleted.**

## Current state (read before building; reuse, do not rebuild)

What actually prompts today, and what is already shaped for this work:

- **Screen Recording, at launch.** `AppDelegate.bootstrap()` calls `recordingDetector.start()` (line ~249), which runs `update()` -> `ScreenRecordingDetector.detect()` -> `CGWindowListCopyWindowInfo([.optionAll], …)` reading `kCGWindowOwnerName`. On a machine that has not granted Screen Recording, that window-list call is the launch-time probe that can trip the Screen Recording prompt. This is the single TCC-triggering call on the bootstrap path.
- **Clipboard contents, just after launch (macOS 15.4+).** The poller is detect-only by construction (`PasteboardPoller` reads `snapshot.changeCount` and `types()`, neither of which prompts), but `CaptureCoordinator.handle` reads pasteboard CONTENT (`snapshot.string(forType:)` for the classifier, then `snapshot.data(forType:)` per type) on the first real copy. Under the default `accessBehavior == .ask`, that content read trips the per-app pasteboard prompt. feature-07 already short-circuits `.deny` before any read; `.ask` currently PROCEEDS and reads (see `CaptureCoordinatorTests.testAccessAskProceeds`, which this plan inverts).
- **Watched-folder loss already posts a notice, not a prompt.** Confirmed: the `ScreenshotWatcher` posts `watchedFolderAccessLost` (a `.permission` notice) on access loss and resolves it via `onResolveNotice` -> `noticeCenter.resolvePermission(id:)`. No prompt. ui-15 mirrors that authority pattern for the two new capabilities.
- **`OnboardingView` is NOT on the launch path.** Confirmed by search: `Onboarding/OnboardingView.swift` (and `OnboardingViewModel`, `OnboardingStep`) have ZERO references anywhere in `Sources/` or `Tests/`, and no test file. Nothing constructs or shows it. It is dead UI, and its `pasteboard` step (`_ = NSPasteboard.general.changeCount`, a no-op for granting) and `accessibility` step (`AccessibilityPermission.prompt()`) encode the old "mandatory onboarding permission screen" model that ui-15 replaces. Decision in Step 7.
- **`PasteboardAccess` is the version-agnostic seam already in place** (`Capture/PasteboardAccess.swift`): `.allow` / `.ask` / `.deny` / `.unknown`, mapped from `NSPasteboard.AccessBehavior` at the 15.4-gated edge, with `.default` -> `.ask` and `@unknown default` -> `.unknown` (never `.deny`). `PasteboardSnapshotting.pasteboardAccess` exposes it (gated `15.4+` in `SystemPasteboardSnapshot`, `.unknown` default for fakes and the watcher's synthesized snapshots). The capture gate consults this, never raw AppKit.
- **The notice subsystem is data-driven and metadata-only by construction.** `NoticeKind` (severity + `isSuppressible`), `UserNotice` (`detail`, `actions`, `title`, `message`, `id`, factories), `NoticeAction` (+ `logToken` round-trip), `NoticeCenter` (`post` / `resolvePermission(id:)` / the suppress guard), and `NoticeDecision` (pure slicing). A `.permission` kind can NEVER be muted: `NoticeCenter.suppress(_:)` guards on `isSuppressible`, and `NoticeDecision.shouldPresent` returns `true` for a permission kind regardless of the muted set. ui-15 adds two permission kinds that inherit both layers.
- **feature-16 logging is free for notices.** `NoticeCenter.onLog` fires on every post/transition/resolve; `AppDelegate` maps it through `LogStore.makeEntry`. So the two new kinds' post/resolve land in the activity log with no extra wiring. The two app-action lines (dormant-start, grant-resolution) go through the same `AppLog` shim every other app action uses.
- **The deep-link seam ui-13 built for exactly this is shipped:** `SettingsSection.selectionDefaultsKey` (public `"settings.selectedSection"`) and `AppDelegate.openSettings(to: .permissions)` (writes the key, then opens the hand-hosted Settings window). `SettingsSection` and the constant are public. ui-15 is the first consumer.

**Did any of ui-15 already land?** No. The capture path still reads under `.ask`; `recordingDetector.start()` still runs in bootstrap; `OnboardingView` still sits unused. The `NoticeKind`/`NoticeAction`/`SkipReason` enums carry no permission-defer cases. This is unbuilt.

## The constraint everything follows from

**A macOS app cannot grant a TCC permission in process.** It can read status (`CGPreflightScreenCaptureAccess()`, `NSPasteboard.accessBehavior`, `AXIsProcessTrusted()`), trigger the system prompt for some grants by performing the gated action at a user-chosen moment (a user-initiated pasteboard read on 15.4+, the Accessibility prompt), and deep-link the user to the right System Settings pane. It cannot flip a grant itself and is never told the instant one is revoked. So ui-15's honest shape is: **start dormant, surface an in-app notice that explains and links, and resolve the notice when the next read of OS truth shows the grant landed.** The app never reads clipboard content before the per-app choice is `.alwaysAllow`, except the ONE read the user explicitly asks for by clicking "Grant access…".

## The design decisions, locked

1. **`.ask` defers; only `.allow` (and pre-15.4 `.unknown`) read content.** feature-07's `.deny` hard stop stays at the very top of `handle` (unchanged). A new gate, placed AFTER the type-only marker and denied-source checks and BEFORE the first content read (the classifier's `string(forType:)`), turns `.ask` into a content-free skip with the new reason `.accessUndecided`. The marker/denied checks read `types()` only (no bytes, no alert), so running them first means a concealed/transient/denied copy still skips for its precise reason and never raises a spurious clipboard-permission nag; only a clip we would actually read content for triggers the defer. `.unknown` (pre-15.4 / no API) keeps reading exactly as before, so below 15.4 behaviour is unchanged.

2. **The clipboard defer is edge-triggered, with the coordinator as the authority** (mirroring the watcher's folder-notice authority). The coordinator tracks one Bool, `clipboardAccessBlocked`. On the transition into `.ask`-blocked it fires ONE `.accessUndecided` skip (whose `onSkip` the app maps to posting `clipboardAccessNeeded`); on the transition out (the next tick that sees `.allow`/`.unknown`, i.e. the user granted, or `.deny`, i.e. the user explicitly denied) it fires `onClipboardAccessResolved`, which the app maps to `resolvePermission(id:)`. Edge-triggering means a burst of undecided copies posts once and a single grant resolves once, with no per-tick log churn.

3. **The screen-recording detector preflights, gates `start()`, and moves off the launch path.** `ScreenRecordingDetector` gains an injectable `preflight: () -> Bool` (default `CGPreflightScreenCaptureAccess`, which never prompts) and an injectable `windowListProvider: () -> [[String: Any]]` (default wraps `CGWindowListCopyWindowInfo`), mirroring the existing pure-`detect(windows:)` split so the gate is unit-testable with no live API. `start()` returns `Bool`: it no-ops to `true` if already running, returns `false` without ANY window-list probe when the preflight is denied, and only starts the timer when granted. `bootstrap()` no longer calls `start()`; `openPanel` attempts it on every panel show (the mask only matters while the panel is visible). When the panel opens with `maskWhileRecording` on but the preflight denied, the app posts `screenRecordingNeeded`.

4. **The window-level capture exclusion is independent and stays on.** Deferring the detector does NOT expose panel content to a recording: `PanelWindow` keeps `sharingType = .none` via `ScreenCapturePolicy` (design.md §6.5, layer 1), which is unconditional in release and untouched here. The detector only drives the EXTRA in-content mask (layer 2). So ui-15's tradeoff is explicit and safe: a user who never grants Screen Recording loses only the secondary in-content mask, never the primary "panel hidden from capture" guarantee. State this in the notice copy so the user is reassured.

5. **Two new `.permission` NoticeKinds, both never suppressible, metadata only.** `clipboardAccessNeeded` and `screenRecordingNeeded` (appended last in `NoticeKind`, the project's CaseIterable-stability discipline). Both map to `severity == .permission`, so `isSuppressible == false` falls out and the two enforcement layers (the `NoticeCenter.suppress` guard, `NoticeDecision.shouldPresent`) cover them with no new code. They share one new metadata-only `Detail` case, `.permissionNeeded(capability:)`, where `PermissionCapability` is `.clipboard` / `.screenRecording`; the notice carries no folder id, no bytes, no source app, no content.

6. **Three new `NoticeActions`, each honest and actionable.** `.reviewPermissions` -> `openSettings(to: .permissions)` (the ui-13 seam; on BOTH notices). `.grantClipboardAccess` -> ONE user-initiated pasteboard read so the OS prompt appears when the user expects it (clipboard notice only; the notice only exists on 15.4+). `.openScreenRecordingSettings` -> opens the Screen Recording System Settings pane directly (screen-recording notice only; the app cannot trigger that grant in process, so the honest path is the System Settings link). Each gets a `logToken`, an `actionMessage`, and a `handleNoticeAction` case. The screen-recording notice deep-links straight to the actionable System Settings pane rather than the Permissions overview, so its primary action never dead-ends; it still also offers `.reviewPermissions` so "Review permissions…" is present on both notices (light-plan step 3).

7. **`applicationDidFinishLaunching` brings up the app with NO TCC-triggering call, documented inline.** After ui-15 the only thing that touched TCC at launch (`recordingDetector.start()`) is gone. Keychain/Secure-Enclave key load, `SMAppService` login-item read, search-index decrypt, and the poller (detect-only) are not TCC prompts. A comment in `bootstrap()` pins the "no permission prompt during launch" invariant so a later edit cannot reintroduce a launch probe.

8. **`OnboardingView` is deleted, not wired.** It is dead UI, its model is the launch-time permission-demanding walkthrough ui-15 exists to replace, and ui-13 (Permissions pane) + ui-15 (on-demand notices) already cover the entire permission story non-modally. Deleting it is the lowest-risk option (zero references to break) and removes a second, contradictory permission surface. (Step 7.)

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` | Add `SkipReason.accessUndecided`. Add the `.ask` defer gate (decision 1) and the `clipboardAccessBlocked` state + `clearClipboardBlockIfNeeded()` resolve seam (decision 2). Add `typealias AccessResolvedHandler` + the `onClipboardAccessResolved` stored callback + init param. |
| `Sources/CopyNestCore/Capture/PasteboardAccess.swift` | Comment-only: update the `.ask` doc line ("the OS decides; proceed") to note that the CAPTURE PATH now defers on `.ask` (the enum mapping `.ask`/`.default -> .ask` is unchanged; only what the coordinator does with it changed). |
| `Sources/CopyNestCore/Security/ScreenRecordingDetector.swift` | Add injectable `preflight` + `windowListProvider` (decision 3); make `start()` return `Bool`, gated on `preflight()`, idempotent-if-running; route `update()` through `windowListProvider()`; add `isScreenRecordingGranted()`; extract `fetchWindowList()` wrapping `CGWindowListCopyWindowInfo`. Keep `detect(windows:)` pure and unchanged. |
| `Sources/CopyNestCore/Notifications/UserNotice.swift` | `NoticeKind` += `clipboardAccessNeeded`, `screenRecordingNeeded` (last); `severity` += both -> `.permission`. Add `enum PermissionCapability` + `Detail.permissionNeeded(capability:)`. Add the `.permissionNeeded` arms to `title`, `message`, `actions`. Add factories `clipboardAccessNeeded()` / `screenRecordingNeeded()`. `id` needs no change (`.permissionNeeded` falls to the `default` -> `kind.rawValue`, distinct per kind). |
| `Sources/CopyNestCore/Notifications/NoticeAction.swift` | `NoticeAction` += `reviewPermissions`, `grantClipboardAccess`, `openScreenRecordingSettings`; add their `logToken` + `init?(logToken:)` arms. |
| `Sources/CopyNestCore/Logging/LogMessage.swift` | `skip(reason:…)` += `case .accessUndecided` -> `(.info, "Skipped copy from \(app) · clipboard access undecided")` (the `.accessDenied` style; a notable security observation, `.info` tier). |
| `Sources/CopyNestCore/Logging/LogStore.swift` | `logLevel(for:)` posted/reTriggered inner switch += `clipboardAccessNeeded, screenRecordingNeeded -> .warning`. `postedMessage(_:)` += `.permissionNeeded` arm. `actionMessage(_:_:)` += the three new actions. (All three are exhaustive switches; the new cases are required to compile.) |
| `Sources/CopyNestApp/AppDelegate.swift` | bootstrap: remove `recordingDetector.start()`; construct only; add the dormant-start logging + the inline no-launch-prompt invariant comment. Extend the coordinator's `onSkip` closure to map `.accessUndecided` -> post `clipboardAccessNeeded`; add the coordinator's `onClipboardAccessResolved` closure -> resolve + log. Add `attemptStartRecordingDetector()` (called in `openPanel`) and `recordingDetector?.stop()` in the panel `onHide`. Add `requestClipboardAccessOnce()`. Extend `handleNoticeAction` with the three new action cases. |
| `Sources/CopyNestUI/Onboarding/OnboardingView.swift` | DELETE the file (and the now-empty `Onboarding/` directory). No references exist. |
| `Tests/CopyNestCoreTests/CaptureCoordinatorTests.swift` | REPLACE `testAccessAskProceeds` with the defer test; add the resolve + edge-trigger + ordering tests (Test plan). |
| `Tests/CopyNestCoreTests/ScreenRecordingDetectorTests.swift` | Add the preflight-gate tests (preflight-denied does not probe; preflight-granted starts; idempotent). |
| `Tests/CopyNestCoreTests/NoticeActionsTests.swift` | Extend `representativeNotice(for:)` with the two new kinds; add the two new per-kind action tables. Test 5b + Test 10 then cover them automatically. |
| `Tests/CopyNestCoreTests/NoticeDecisionTests.swift` | Update the exact `NoticeKind.allCases` rawValue array and the `isSuppressible` block; add the "permission kind always presents even if in the muted set" cases for the two new kinds. |
| `Tests/CopyNestCoreTests/NoticeCenterTests.swift` | Add the suppress-rejected + post/resolve-clears tests for both new kinds. |
| `Tests/CopyNestCoreTests/NoticeActionLogTokenTests.swift` | Add the three new actions to the hand-maintained `allCases` list (round-trip + uniqueness). |
| `Tests/CopyNestCoreTests/{LogMessageTests,LogStoreTests}.swift` | Add the `.accessUndecided` skip phrase, the two posted messages + `.warning` level, the three action messages. |
| `docs/feature-implementation.md` | ui-15 row Planned -> Shipped; note no new entitlement/TCC, two new permission notices + one content-free skip reason, OnboardingView removed. |
| `docs/design.md` §5 / §6.5 | Note the detect-first launch invariant (no content read under `.ask`; detector deferred + preflighted) and that the layer-1 `.none` exclusion is independent of the deferred detector. |
| `docs/ui-design.md` §7.2 | Mark the "Screen 2: Pasteboard Permission (mandatory)" onboarding screen SUPERSEDED by ui-15's on-demand notice + Permissions-pane model; note `OnboardingView` removed. |
| `docs/plan/PROGRESS.md` | Add the ui-15 entry + the new test count. |

**Untouched on purpose:** `PasteboardPoller` (already detect-only; no change), `ScreenshotWatcher` (its folder-notice authority is the pattern ui-15 copies, not a thing to edit), `ScreenCapturePolicy` / `PanelWindow` `sharingType` (the independent layer-1 exclusion stays on), `CopyNest.entitlements` (no new entitlement), the ui-13 `PermissionsViewModel`/`PermissionsTab` (ui-15 deep-links to the shipped pane; see Risk 1 for the optional recordingMask-row enhancement), `AccessibilityPermission` (the auto-paste prompt fold is optional, Risk 4).

## Step 1 · Screen Recording: preflight, gate, and move off the launch path

### 1a · The detector seams (`ScreenRecordingDetector`)

Mirror the existing `detect()` / `detect(windows:)` split so the new gate is unit-testable with no live API:

```swift
@MainActor
public final class ScreenRecordingDetector: ObservableObject {
    @Published public private(set) var isRecording: Bool = false
    private var timer: Timer?
    private let preflight: () -> Bool
    private let windowListProvider: () -> [[String: Any]]

    public init(
        preflight: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
        windowListProvider: @escaping () -> [[String: Any]] = { Self.fetchWindowList() }
    ) {
        self.preflight = preflight
        self.windowListProvider = windowListProvider
    }

    /// Whether Screen Recording is granted, read with NO prompt (CGPreflight never prompts).
    public func isScreenRecordingGranted() -> Bool { preflight() }

    /// Returns whether the detector is now running. Idempotent: a no-op `true` if already
    /// running. When the preflight is DENIED it returns `false` WITHOUT touching the window
    /// list (no probe, no prompt) so the caller can post `screenRecordingNeeded` instead.
    @discardableResult
    public func start(interval: TimeInterval = 2.0) -> Bool {
        if timer != nil { return true }
        guard preflight() else { return false }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
        return true
    }

    public func stop() { timer?.invalidate(); timer = nil }

    private func update() {
        let recording = Self.detect(windows: windowListProvider())
        if recording != isRecording { isRecording = recording }
    }

    /// The single live OS-touching edge (mirrors SystemPasteboardSnapshot.pasteboardAccess).
    static func fetchWindowList() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    // detect(windows:) and recordingOwnerHints stay EXACTLY as today (their 5 tests are unchanged).
}
```

The old static `detect()` (which fetched then called `detect(windows:)`) is no longer needed; `update()` routes through the injected provider instead. Keep `detect(windows:)` and `recordingOwnerHints` byte-for-byte so `ScreenRecordingDetectorTests`' five existing cases pass untouched.

### 1b · Bootstrap stops probing

In `AppDelegate.bootstrap()` replace:

```swift
let recordingDetector = ScreenRecordingDetector()
recordingDetector.start()                 // <-- the launch-time probe; REMOVE the start()
self.recordingDetector = recordingDetector
```

with construct-only, plus the dormant-start log (Step 5 logging):

```swift
let recordingDetector = ScreenRecordingDetector()
self.recordingDetector = recordingDetector
// ui-15: do NOT start the detector here. Starting it reads CGWindowList, which can trip the
// Screen Recording prompt at launch. The mask only matters while the panel is visible, so the
// detector starts on first panel open (attemptStartRecordingDetector), gated by a no-prompt
// preflight. The window stays hidden from capture via sharingType = .none regardless (design.md
// §6.5 layer 1), so deferring the detector never exposes panel content.
if settings.maskWhileRecording && !recordingDetector.isScreenRecordingGranted() {
    appLog.info("permissions", "Started dormant: screen recording not granted")
}
```

### 1c · Start on panel show, stop on panel hide

In `openPanel`, after `panel.show()`, call `attemptStartRecordingDetector()`. In `buildPanelIfNeeded`'s `window.onHide` closure, add `recordingDetector?.stop()` alongside `panelDidHide()` (the mask is only needed while the panel is visible; this keeps the detector dormant otherwise, true least-privilege).

```swift
/// Try to bring up the recording-mask detector for the visible panel. start() preflights with no
/// prompt: granted -> it runs (and we resolve any pending notice + log the first transition);
/// ungranted with the mask wanted -> we post screenRecordingNeeded once (deduped by id). The
/// panel is excluded from capture by .none either way; this only drives the extra in-content mask.
private func attemptStartRecordingDetector() {
    guard let recordingDetector else { return }
    if recordingDetector.start() {
        if noticeCenter?.inbox.contains(where: { $0.notice.kind == .screenRecordingNeeded }) == true {
            noticeCenter?.resolvePermission(id: NoticeKind.screenRecordingNeeded.rawValue)
            appLog?.info("permissions", "Screen recording granted, detector started")
        }
        return
    }
    guard settings.maskWhileRecording else { return }
    let alreadyShown = noticeCenter?.inbox.contains { $0.notice.kind == .screenRecordingNeeded } ?? false
    if !alreadyShown { noticeCenter?.post(.screenRecordingNeeded()) }
}
```

`inbox` (Active ∪ Snoozed ∪ Closed-this-session) is the de-dupe check, so a snoozed/closed notice is not re-posted (no re-arm, no log spam) on every panel open; it re-posts only after a real resolve. The `recordingMaskObserver` subscription in `buildPanelIfNeeded` is unchanged: it mirrors `$isRecording` into the VM and stays subscribed across stop/start (a stopped detector simply stops publishing; the next `start()` `update()`s the current truth).

## Step 2 · Clipboard: read content only after consent (15.4+ only)

### 2a · The new content-free skip reason

In `CaptureCoordinator.SkipReason`, add (next to `accessDenied`):

```swift
case accessDenied        // the user set accessBehavior = .alwaysDeny for CopyNest (feature-07)
case accessUndecided     // ui-15: accessBehavior == .ask; defer rather than read+prompt
```

### 2b · The resolve seam

Add the callback and the one-Bool state:

```swift
/// Fired when per-app clipboard access leaves the .ask-blocked state (the user granted -> .allow,
/// or explicitly denied -> .deny). Edge-triggered; the app maps it to resolvePermission(id:) for
/// the clipboardAccessNeeded notice. Carries nothing, runs off the main actor; the app hops.
public typealias AccessResolvedHandler = @Sendable () -> Void
private let onClipboardAccessResolved: AccessResolvedHandler?

/// True once we've posted clipboardAccessNeeded for the current .ask period; cleared on the flip
/// out. Keeps the defer edge-triggered: one notice per blocked period, one resolve per grant.
private var clipboardAccessBlocked = false
```

Thread `onClipboardAccessResolved` through `init` (defaulted `nil`, like `onSkip`/`onFailure`/`onCapture`).

### 2c · The gate in `handle(...)`

Keep feature-07's `.deny` short-circuit at the very top (unchanged), then place the `.ask` gate after the type-only marker and denied-source checks and immediately before the first content read:

```swift
public func handle(snapshot:…, gateClipboardImages: Bool = true) async {
    // feature-07: .deny is the hardest stop, before ANY read. A flip to .deny also clears a
    // pending clipboardAccessNeeded (the "undecided" ask is over: the user chose deny).
    if snapshot.pasteboardAccess == .deny {
        clearClipboardBlockIfNeeded()
        noteSkip(.accessDenied, snapshot.types(), app: sourceAppName)
        return
    }

    let types = snapshot.types()

    if let skip = markerSkipReason(in: types) {                 // type-only: no content, no alert
        noteSkip(skip, types, app: sourceAppName)
        return
    }
    if let bundleID = sourceBundleID, settings.deniedBundleIDs.contains(bundleID) {  // type-only
        noteSkip(.deniedSource, types, app: sourceAppName)
        return
    }

    // ui-15: .ask means the user has not made the per-app clipboard choice yet (15.4+). Reading
    // contents now would trip the OS prompt, so DEFER: read nothing, surface the in-app notice via
    // onSkip(.accessUndecided). Edge-triggered so a burst of undecided copies posts once. This sits
    // before the first content read (the classifier string() below). .unknown (pre-15.4 / no API)
    // and .allow fall through and read exactly as before, clearing any pending block first.
    if snapshot.pasteboardAccess == .ask {
        if !clipboardAccessBlocked {
            clipboardAccessBlocked = true
            noteSkip(.accessUndecided, types, app: sourceAppName)
        }
        return
    }
    clearClipboardBlockIfNeeded()                               // .allow / .unknown reached here

    let text = snapshot.string(forType: PasteboardUTI.utf8PlainText)   // first CONTENT read
    // … rest of handle() unchanged …
}

private func clearClipboardBlockIfNeeded() {
    guard clipboardAccessBlocked else { return }
    clipboardAccessBlocked = false
    onClipboardAccessResolved?()
}
```

Because `clipboardAccessBlocked` can only be set under `.ask` (which only occurs on 15.4+), the resolve seam is inert below 15.4: `.unknown` never blocks, so `clearClipboardBlockIfNeeded()` is a no-op and the path is byte-for-byte the pre-ui-15 behaviour. The marker/denied checks running before the `.ask` gate is the locked ordering of decision 1 (a concealed copy under `.ask` skips as `.concealedMarker`, no permission nag, still zero content read).

### 2d · `PasteboardAccess.swift` comment

Update the `.ask` doc comment only. The mapping is unchanged (`.ask`/`.default -> .ask`, `@unknown default -> .unknown`); what changed is that the CAPTURE PATH now defers on `.ask` instead of proceeding. Reword the inline `// NSPasteboardAccessBehaviorAsk (and .default: the OS decides; proceed)` to note the coordinator defers (no read) on `.ask` per ui-15, so the comment does not contradict the code.

## Step 3 · The two new NoticeKinds + the deep-link actions

### 3a · `NoticeKind` (append last) + severity

```swift
case oversizedImageSkipped
case clipboardCaptureFailed
case watchedFolderAccessLost
case clipboardAccessNeeded     // ui-15: accessBehavior == .ask; capture deferred until granted
case screenRecordingNeeded     // ui-15: recording mask wants Screen Recording (preflight denied)

public var severity: NoticeSeverity {
    switch self {
    case .oversizedImageSkipped: return .advisory
    case .clipboardCaptureFailed, .watchedFolderAccessLost,
         .clipboardAccessNeeded, .screenRecordingNeeded: return .permission
    }
}
```

`isSuppressible` (`severity == .advisory`) needs no edit: both new kinds become non-suppressible automatically, and both enforcement layers (`NoticeCenter.suppress` guard, `NoticeDecision.shouldPresent`) already key off `isSuppressible`/severity. This is the security invariant the Step 6 tests pin.

### 3b · The metadata-only detail

```swift
public enum PermissionCapability: Sendable, Equatable { case clipboard, screenRecording }

public enum Detail: Sendable, Equatable {
    case oversizedImage(limitBytes: Int, sourceApp: String?)
    case captureFailed(reason: CaptureFailureReason, sourceApp: String?)
    case watchedFolderAccessLost(folderID: UUID, folderDisplayName: String)
    case permissionNeeded(capability: PermissionCapability)   // ui-15: no id, no bytes, no content
}
```

### 3c · `title` / `message` / `actions` arms

```swift
// title
case .permissionNeeded(let capability):
    switch capability {
    case .clipboard:       return "Clipboard access needed"
    case .screenRecording: return "Recording mask needs permission"
    }

// message
case .permissionNeeded(let capability):
    switch capability {
    case .clipboard:
        return "CopyNest reads your clipboard to save what you copy. macOS hasn't been told to allow that yet. Grant access to start capturing."
    case .screenRecording:
        return "CopyNest masks your history while your screen is recorded, which needs Screen Recording permission to detect a recording. The panel is hidden from capture either way."
    }

// actions (then .later is appended universally, as for every kind)
case .permissionNeeded(let capability):
    switch capability {
    case .clipboard:
        list = [
            .init(id: .grantClipboardAccess, title: "Grant access…", role: .primary),
            .init(id: .reviewPermissions, title: "Review permissions…", role: .standard),
        ]
    case .screenRecording:
        list = [
            .init(id: .openScreenRecordingSettings, title: "Open System Settings…", role: .primary),
            .init(id: .reviewPermissions, title: "Review permissions…", role: .standard),
        ]
    }
```

Factories:

```swift
public static func clipboardAccessNeeded() -> UserNotice {
    UserNotice(kind: .clipboardAccessNeeded, detail: .permissionNeeded(capability: .clipboard))
}
public static func screenRecordingNeeded() -> UserNotice {
    UserNotice(kind: .screenRecordingNeeded, detail: .permissionNeeded(capability: .screenRecording))
}
```

`id` is unchanged: `.permissionNeeded` falls to the `default` arm (`kind.rawValue`), so the two notices have stable, distinct ids (`"clipboardAccessNeeded"` / `"screenRecordingNeeded"`) the resolve seam targets.

### 3d · `NoticeAction` (append) + tokens

```swift
case reviewPermissions          // open Settings ▸ Permissions (ui-13 deep-link)
case grantClipboardAccess       // one user-initiated read so the 15.4+ pasteboard prompt appears
case openScreenRecordingSettings // open the Screen Recording System Settings pane directly
```

Add matching arms to `logToken` (`"reviewPermissions"`, `"grantClipboardAccess"`, `"openScreenRecordingSettings"`) and `init?(logToken:)`. The hand-maintained `NoticeActionLogTokenTests.allCases` array gains all three (the round-trip + uniqueness test).

## Step 4 · The app-side dispatch (Core stays UI-free)

Core only declares the action ids; the app performs them. Extend `AppDelegate.handleNoticeAction`:

```swift
case .reviewPermissions:
    noticeCenter.noteAction(.reviewPermissions, on: notice)
    openSettings(to: .permissions)                     // ui-13 seam: writes selectionDefaultsKey, opens window
case .grantClipboardAccess:
    noticeCenter.noteAction(.grantClipboardAccess, on: notice)
    requestClipboardAccessOnce()
case .openScreenRecordingSettings:
    noticeCenter.noteAction(.openScreenRecordingSettings, on: notice)
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
        NSWorkspace.shared.open(url)
    }
```

The clipboard notice is posted from the coordinator's `onSkip(.accessUndecided)`; extend the bootstrap `onSkip` closure (which today only handles `.oversizedImage`):

```swift
onSkip: { [weak self] reason, _ in
    switch reason {
    case .oversizedImage:   Task { @MainActor in self?.postOversizeNotice() }
    case .accessUndecided:  Task { @MainActor in self?.noticeCenter?.post(.clipboardAccessNeeded()) }
    default: break
    }
},
```

No de-dupe guard is needed app-side: the coordinator already edge-triggers `.accessUndecided` once per blocked period (decision 2), and `post` keys on `notice.id`. Wire the resolve seam in the coordinator init:

```swift
onClipboardAccessResolved: { [weak self] in
    Task { @MainActor in
        guard let self, let center = self.noticeCenter else { return }
        // Only log/act if the notice was actually pending (the seam fires only on the .ask->usable
        // flip, which only happens after we posted, so this is the real grant transition).
        if center.inbox.contains(where: { $0.notice.kind == .clipboardAccessNeeded }) {
            center.resolvePermission(id: NoticeKind.clipboardAccessNeeded.rawValue)
            self.appLog?.info("permissions", "Clipboard access granted, capture started")
        }
    }
}
```

The one sanctioned pre-`.alwaysAllow` content read:

```swift
/// The user clicked "Grant access…": perform ONE user-initiated pasteboard read so the macOS
/// pasteboard-privacy prompt appears at a moment the user expects it (they asked for it). This is
/// the ONLY place CopyNest reads pasteboard CONTENT before accessBehavior is .alwaysAllow, and it
/// is strictly in response to the user's click (the consent gesture). We read and discard; we
/// store nothing. After the user picks "Always Allow", the NEXT copy's capture tick sees .allow,
/// reads+stores normally, and the coordinator's resolve seam clears the notice.
private func requestClipboardAccessOnce() {
    if #available(macOS 15.4, *) {
        _ = NSPasteboard.general.string(forType: .string)
    }
}
```

(The clipboard item already on the pasteboard when the user grants is not retroactively captured; the next copy is. Acceptable and documented in the notice's "Grant access…" intent.)

## Step 5 · feature-16 logging

- **The two new NoticeKinds log post/resolve for free** through `noticeCenter.onLog` -> `LogStore.makeEntry`. `LogStore.logMessage` already builds the `.posted`/`.resolved` strings generically (it reads `notice.kind.rawValue` for resolve and `postedMessage(notice)` for post). The only required `LogStore` edits are the three exhaustive switches: `logLevel` posted/reTriggered (`+ clipboardAccessNeeded, screenRecordingNeeded -> .warning`, matching `watchedFolderAccessLost`), `postedMessage` (`+ .permissionNeeded -> "Clipboard access needed" / "Screen recording access needed"`), and `actionMessage` (`+ .reviewPermissions -> "Opened the Permissions settings"`, `.grantClipboardAccess -> "Requested clipboard access"`, `.openScreenRecordingSettings -> "Opened Screen Recording settings"`).
- **Two metadata-only `AppLog.info` app lines, category `"permissions"`** (the same channel ui-13 logs its two lines on):
  - Dormant-start (in `bootstrap`, one-time read of OS truth, no prompt): `"Started dormant: screen recording not granted"` when `maskWhileRecording` is on and the preflight is denied; `"Started dormant: clipboard access undecided"` when `pasteboardAccess == .ask` (read once via `SystemPasteboardSnapshot().pasteboardAccess`; only on 15.4+ does it ever return `.ask`).
  - Grant-resolution: `"Clipboard access granted, capture started"` (the resolve closure) and `"Screen recording granted, detector started"` (`attemptStartRecordingDetector`).
- **The invariant is observable.** A clean launch records the dormant-start line(s) and NO TCC-triggering action; a regression that reintroduces a launch-time probe (a `recordingDetector.start()` in bootstrap, an unguarded content read) shows up as a launch the user never consented to. The `.accessUndecided` skip line (`LogMessage.skip`) is the per-copy "Skipped copy from APP · clipboard access undecided" (`.info`, category `"capture"`), distinct from the one-time bootstrap dormant line.

Add the bootstrap dormant clipboard line beside the screen-recording one:

```swift
if #available(macOS 15.4, *), SystemPasteboardSnapshot().pasteboardAccess == .ask {
    appLog.info("permissions", "Started dormant: clipboard access undecided")
}
```

## Step 6 · `OnboardingView` decision

**Delete it.** Remove `Sources/CopyNestUI/Onboarding/OnboardingView.swift` (`OnboardingView`, `OnboardingViewModel`, `OnboardingStep`) and the now-empty `Onboarding/` directory. Rationale (decision 8): it has zero references and zero tests (confirmed by search), it is not on the launch path, and its model is exactly the launch-time, permission-demanding "mandatory onboarding" flow ui-15 exists to replace. ui-13's Permissions pane and ui-15's on-demand notices already cover the whole permission story non-modally and honestly. Wiring it as an opt-in walkthrough would add a window lifecycle (retain/close/policy-flip, like the four existing policy windows), a menu entry, and a SECOND permission-request surface that duplicates ui-13/ui-15 and contradicts the no-demands-at-launch philosophy. Deletion is the lower-risk option: nothing to break, one fewer contradictory surface. Update `docs/ui-design.md` §7.2 (the "mandatory" onboarding screen) to mark it superseded.

## Bootstrap invariant (inline)

Add at the top of `bootstrap()` a comment that future edits must honour:

```swift
// ui-15 invariant: applicationDidFinishLaunching must bring up the menu bar, poller (detect-only:
// changeCount + types() never prompt), and stores with NO TCC-triggering call. The clipboard read
// is deferred (the coordinator skips .ask as .accessUndecided), and the recording-mask detector is
// NOT started here (it preflights + starts on first panel open). Do not add a launch-time content
// read or a recordingDetector.start() back into this path.
```

## Security / invariants (must hold)

- **No content is read before consent.** Under `.ask` the coordinator reads `types()` only (no bytes, no alert) and returns; the FIRST content read (`string(forType:)`) is unreachable on the `.ask` path. The single exception is `requestClipboardAccessOnce()`, which reads ONCE strictly because the user clicked "Grant access…" (the consent gesture), and stores nothing. `.deny` remains the hardest stop, before any read (feature-07, unchanged).
- **The deferred detector never exposes panel content.** The layer-1 capture exclusion (`sharingType = .none` via `ScreenCapturePolicy`) is independent and unconditional in release; deferring the detector removes only the secondary in-content mask, never the primary exclusion. The notice copy states this so the user is not misled.
- **A permission notice can never be muted.** Both new kinds are `.permission`, so `isSuppressible == false`; `NoticeCenter.suppress` rejects them (no write to `suppressedNotices`) and `NoticeDecision.shouldPresent` returns `true` even if a raw value leaked into the muted set. A muted clipboard/recording notice would silently disable a capability the user relies on, so this is a release-blocker invariant (Test plan, flagged).
- **Notices carry metadata only.** `.permissionNeeded(capability:)` holds a capability tag, nothing else; `title`/`message` are computed from it; no folder id, bytes, source app, preview, or content. Nothing logged carries content: the bootstrap/resolve lines are fixed strings, the skip line is "… · clipboard access undecided", the onLog lines are kind/transition only.
- **The app states OS truth, never optimism.** Status is read live (`CGPreflightScreenCaptureAccess`, `pasteboardAccess`) and a notice is resolved only when the next read shows the grant landed (the coordinator's resolve tick for clipboard, the preflight passing on panel open for screen recording). The app never marks a grant it does not have.
- **No new entitlement, no new TCC permission.** `CGPreflightScreenCaptureAccess()` and `NSPasteboard.accessBehavior` are read-only status checks; the one user-initiated read uses the existing pasteboard access; the deep-links open System Settings. `CopyNest.entitlements` is unchanged.
- **No debug-only weakening.** ui-15 adds no escape hatch; the only capture-protection override stays the `#if DEBUG` `ScreenCapturePolicy`, untouched.

## Non-goals (explicit)

- **No automatic Screen Recording grant.** The app cannot trigger that grant meaningfully without forcing the heavy "record your screen" prompt, so the screen-recording notice deep-links to System Settings (the honest path). `CGRequestScreenCaptureAccess()` is deliberately not called.
- **No onboarding walkthrough.** ui-15 deletes `OnboardingView`; it does not build a replacement wizard. The Permissions pane (ui-13) + notices (ui-15) are the permission surface.
- **No Permissions-pane rework.** ui-15 deep-links to the shipped ui-13 pane and to System Settings; making the pane's `recordingMask` row actionable is a small optional follow-up (Risk 1), not in this plan's default scope.
- **No change below macOS 15.4.** `.unknown` proceeds exactly as before; no `.ask` ever occurs, so no clipboard notice and no resolve seam fire. The screen-recording defer is version-independent (CGPreflight exists pre-15.4) and is a pure behaviour improvement (no launch probe) there too.
- **feature-07b async detect APIs stay deferred.** ui-15 keeps the synchronous detect-first funnel (changeCount + types); it does not adopt `detectPatterns`/`detectValues`.

## Test plan

XCTest, Core target (the headless surface). All fakes inject the access/preflight values with no live OS; recording spies assert the metadata-only lines. Security-relevant tests are flagged. The one EXISTING test that inverts is called out.

### `CaptureCoordinatorTests.swift`

| # | Test | Intent | Assertions |
|---|---|---|---|
| C1 | `testAskDefersWithoutContentRead` **(SECURITY; REPLACES `testAccessAskProceeds`)** | the headline defer | `ContentReadRecordingPasteboard(types: [utf8PlainText], pasteboardAccess: .ask)` -> `onSkip == .accessUndecided`, `contentReads == []` (no `string()`/`data()`), `insertedCount == 0`. |
| C2 | `testAllowReadsAndStores` | `.allow` reads | `FakePasteboard(…, pasteboardAccess: .allow)` with text -> `insertedCount == 1`, no skip. (The shipped `testAccessAllowProceeds` already covers this; keep it.) |
| C3 | `testAskThenAllowResolvesOnce` **(SECURITY)** | resolve seam | one instance: `handle(.ask)` -> resolve spy count 0; then `handle(.allow, data)` -> resolve spy count 1, `insertedCount == 1`. |
| C4 | `testAskIsEdgeTriggered` | one notice per period | two `.ask` ticks -> `onSkip(.accessUndecided)` fires exactly once. |
| C5 | `testUnknownProceedsAndNeverResolves` | below-15.4 unchanged | `.unknown` with text -> `insertedCount == 1`, no skip, resolve spy count 0. (Extends the shipped `testAccessUnknownProceeds`.) |
| C6 | `testDenyStillHardStopsBeforeAnyRead` **(SECURITY)** | feature-07 intact | `.deny` via `ContentReadRecordingPasteboard` -> `.accessDenied`, `contentReads == []`, `insertedCount == 0` (the shipped `testAccessDenyShortCircuitsWithoutAnyContentRead` + `testDenyBeatsMarkersAndDeniedSource` stay green). |
| C7 | `testConcealedUnderAskSkipsForMarkerNotPermission` **(SECURITY-adjacent)** | gate ordering (decision 1) | `ContentReadRecordingPasteboard(types: [concealed, utf8PlainText], pasteboardAccess: .ask)` -> `onSkip == .concealedMarker` (not `.accessUndecided`), `contentReads == []`. |
| C8 | `testDenyFlipResolvesPendingClipboardBlock` | `.ask` -> `.deny` clears | `handle(.ask)` then `handle(.deny)` -> resolve spy count 1 and `.accessDenied` logged. |

### `ScreenRecordingDetectorTests.swift`

| # | Test | Intent | Assertions |
|---|---|---|---|
| S1 | `testPreflightDeniedDoesNotProbeWindowList` **(SECURITY)** | no launch probe | inject `preflight: { false }` + a spy `windowListProvider`; `start()` returns `false`, the provider call count is `0`, `isRecording` stays `false`. |
| S2 | `testPreflightGrantedStartsAndDetects` | granted path | inject `preflight: { true }` + a provider returning a recorder-named, shared window; `start()` returns `true` and (after one `update`) `isRecording == true`. |
| S3 | `testStartIsIdempotentWhenRunning` | idempotent | granted; two `start()` calls both return `true`, the second does not re-fetch (provider call count unchanged). |
| (existing) | the five `detect(windows:)` cases | unchanged | pass untouched (the pure decision is not edited). |

### `NoticeActionsTests.swift` / `UserNoticeTests.swift`

| # | Test | Intent | Assertions |
|---|---|---|---|
| N1 | `testClipboardAccessNeededActionsAreData` | per-kind table | `UserNotice.clipboardAccessNeeded().actions == [grantClipboardAccess(primary), reviewPermissions(standard), later(cancel)]`. |
| N2 | `testScreenRecordingNeededActionsAreData` | per-kind table | `UserNotice.screenRecordingNeeded().actions == [openScreenRecordingSettings(primary), reviewPermissions(standard), later(cancel)]`. |
| N3 | (extend `representativeNotice(for:)`) | guard coverage | the two new kinds map to their factories so Test 5b (`testPermissionKindRendersNoSuppressButton`) and Test 10 (`testEveryKindEndsWithLaterAndIsNonEmpty`) cover them automatically. |

### `NoticeDecisionTests.swift`

| # | Test | Intent | Assertions |
|---|---|---|---|
| D1 | `testAllCasesRawValuesUpdated` | enum stability | `NoticeKind.allCases.map(\.rawValue)` equals the exact array with the two new kinds appended last. |
| D2 | `testNewPermissionKindsNotSuppressible` **(SECURITY)** | invariant layer 1 | `clipboardAccessNeeded.isSuppressible == false`, `screenRecordingNeeded.isSuppressible == false`; both `.severity == .permission`. |
| D3 | `testNewPermissionKindsAlwaysPresentEvenIfMuted` **(SECURITY)** | invariant layer 2 | `shouldPresent(kind: .clipboardAccessNeeded, suppressed: [".clipboardAccessNeeded".rawValue]) == true`; same for screen recording. |

### `NoticeCenterTests.swift`

| # | Test | Intent | Assertions |
|---|---|---|---|
| K1 | `testSuppressRejectsNewPermissionKinds` **(SECURITY, release blocker)** | the suppress guard | `suppress(.clipboardAccessNeeded)` and `suppress(.screenRecordingNeeded)` leave `settings.suppressedNotices` empty (no write, no log). |
| K2 | `testPostThenResolveClipboardAccessNeededClears` | resolve | post `.clipboardAccessNeeded()`, then `resolvePermission(id: NoticeKind.clipboardAccessNeeded.rawValue)` -> not in `listed`/`inbox`, one `.resolved` onLog event. |
| K3 | `testPostThenResolveScreenRecordingNeededClears` | resolve | same for `.screenRecordingNeeded()`. |

### `NoticeActionLogTokenTests.swift` / `LogMessageTests.swift` / `LogStoreTests.swift`

| # | Test | Intent | Assertions |
|---|---|---|---|
| L1 | (extend `allCases`) | round-trip | the three new actions round-trip through `logToken`; tokens stay unique. |
| L2 | `testAccessUndecidedSkipPhrase` | skip mapping | `LogMessage.skip(reason: .accessUndecided, sourceAppName: "Notes", …) == (.info, "Skipped copy from Notes · clipboard access undecided")`. |
| L3 | `testPostedMessageAndLevelForNewKinds` | onLog mapping | `postedMessage` for each new notice is its fixed metadata string; `logLevel(.posted)` for both kinds is `.warning`. |
| L4 | `testActionMessagesForNewActions` | onLog mapping | the three new `actionMessage` strings. |

### Handed to the user (live pass)

- A fresh launch on a machine that has not granted Screen Recording and is on a 15.4+ pasteboard-privacy preview host (`defaults write ai.copynest.CopyNest EnablePasteboardPrivacyDeveloperPreview -bool yes`): the menu-bar icon appears and NO system dialog pops; the log shows the dormant-start line(s) and no TCC action.
- Copy something: `clipboardAccessNeeded` appears (badge + popover + panel banner), not a system prompt. Click "Grant access…": the OS pasteboard prompt appears; pick "Always Allow"; the next copy is captured and the notice clears; the log shows "Clipboard access granted, capture started".
- Open the panel with Screen Recording ungranted and the mask on: `screenRecordingNeeded` appears; the panel still works and stays hidden from a live recording (`.none`); "Open System Settings…" lands on the Screen Recording pane; grant it, reopen the panel, the notice clears and the mask engages.
- "Review permissions…" from either notice lands on Settings ▸ Permissions (`openSettings(to: .permissions)`).
- Confirm no Onboarding window exists anywhere (it is deleted).

Suite baseline is **691** test functions at HEAD (`943de24`). This adds ~22 (≈8 coordinator incl. 1 replaced, 3 detector, 3 actions, 3 decision, 3 center, 1 logtoken, 4 logmessage/store) and edits two shipped tests (`testAccessAskProceeds` replaced; `representativeNotice(for:)` extended), for a post-change total near **712**.

## Done-criteria checklist

Refined from the light plan's "Done when", each test- or step-checkable.

- [ ] **A fresh launch pops NO system permission dialog** and shows the menu-bar icon. *Verify:* the bootstrap no-`start()` change + the no-launch-prompt invariant comment + S1 (no probe) + C1 (no read under `.ask`) + the live launch pass.
- [ ] **An in-app permission notice appears for each not-yet-granted capability when it is exercised** (clipboard on first copy under `.ask`; screen recording on panel open with the mask on + preflight denied), explaining the need and deep-linking; neither is suppressible. *Verify:* C1, N1/N2, K1, D2/D3 + the live pass.
- [ ] **Clipboard contents are not read while `accessBehavior == .ask`;** capture begins once granted, with no silent pre-consent read. *Verify:* C1 (zero content reads), C2/C3 + the live grant pass.
- [ ] **The detector starts only after the panel opens and only when granted; the panel still works ungranted** (and stays `.none`-excluded). *Verify:* S1/S2 + `attemptStartRecordingDetector` + the live pass.
- [ ] **Notices clear automatically when the permission lands** (clipboard on the next capture tick; screen recording on the next panel open). *Verify:* C3/C8, K2/K3 + the live pass.
- [ ] **`OnboardingView` is removed** (no dead UI, no references). *Verify:* the deletion + a build with no broken references + grep.
- [ ] **The dormant-start and grant-resolution each emit one metadata-only `AppLog` line;** a clean launch logs the dormant line(s) and no pre-consent read. *Verify:* L3 (notice lines) + the bootstrap/resolve `appLog.info` calls + the live log read.
- [ ] **`swift build` (0 warnings) and `swift test` green (~712),** including C1 (`.ask` defers + posts), C2 (`.allow` reads), S1 (preflight-denied does not probe), D2/D3/K1 (the two new kinds are `.permission` and unmutable), C3 (a grant clears the notice), and C5 (below-15.4 unchanged).

## Risks / open questions (recommendation first; act, do not block)

1. **The screen-recording deep-link could also live in the Permissions pane.** ui-13 ships the `recordingMask` row as always-on info ("Detected with no Screen Recording permission") because at ui-13 time the detector was believed to need no grant. ui-15 ties the mask to a Screen Recording grant, so that copy is now slightly stale. Recommendation: ship ui-15 with the screen-recording notice deep-linking STRAIGHT to the actionable Screen Recording System Settings pane (self-contained, zero ui-13 risk), and treat "make the Permissions pane's `recordingMask` row show an attention state + a `Privacy_ScreenCapture` deep-link when the mask is on and the preflight is denied" as a small, optional ui-13 follow-up (it would re-open `PermissionsViewModel` and shift `testAlwaysOnGroupRows`). Not required for ui-15 to be fully actionable.
2. **`kCGWindowOwnerName` and the Screen Recording grant.** Whether owner-name reads strictly require Screen Recording on the current OS is the kind of TCC behaviour that drifts across releases. ui-15 sidesteps the uncertainty: it preflights (never prompts) and refuses to probe the window list when ungranted, so it cannot trip the prompt regardless of the exact owner-name rule. The tradeoff (the in-content mask needs the grant) is deliberate and the primary `.none` exclusion is unaffected (decision 4). Confirm on-device that a granted machine still detects recordings (S2 covers the logic; the live pass covers the wiring).
3. **`requestClipboardAccessOnce()` reads the current clipboard to trigger the prompt; the item present at grant time is not captured.** Recommendation: accept it (the next copy is captured, and forcing a retroactive capture would mean a second read + a poller nudge for marginal gain). Documented in the action's intent.
4. **Folding the auto-paste Accessibility prompt into an `accessibilityNeeded` notice is OPTIONAL and out of default scope.** `promptForAccessibilityOnce()` already fires only on a user action (a failed auto-paste), not at launch, so it is not a launch-prompt problem. Converting it to a fourth `.permission` notice would add consistency but also a kind + actions + tests for no launch-behaviour gain. Recommendation: defer; ui-15 is about the launch path.
5. **No live automation this loop.** The render, the two system prompts, the deep-links, and the live grant/resolve are the user's checks (the standing preference: ask before any `copynest-ui-automation` pass). The headless logic (the coordinator gate, the detector seam, the notice model) is fully unit-covered.

---
*Generated: 2026-06-27*
*Based: docs/plan/ui-15-defer-launch-permission-prompts.md (source light plan), docs/plan/ui-13-permissions-settings-detailed.md + ui-19-settings-logs-detailed.md (format/depth/voice model), docs/design.md §2.3/§5/§6.5, docs/ui-design.md §7.2/§8.5, CLAUDE.md §5-§7, source at HEAD 943de24: Sources/CopyNestApp/AppDelegate.swift (bootstrap / recordingDetector.start / openPanel / buildPanelIfNeeded / handleNoticeAction / onSkip / openSettings(to:)), Sources/CopyNestCore/Capture/{CaptureCoordinator,PasteboardAccess,PasteboardPoller}.swift, Sources/CopyNestCore/Security/{ScreenRecordingDetector,AccessibilityPermission}.swift, Sources/CopyNestCore/Notifications/{NoticeCenter,UserNotice,NoticeAction,NoticeDecision,NoticeLifecycle}.swift, Sources/CopyNestCore/Logging/{AppLog,LogStore,LogMessage}.swift, Sources/CopyNestUI/Onboarding/OnboardingView.swift (confirmed dead), Sources/CopyNestUI/Settings/PermissionsViewModel.swift (ui-13 shipped), Tests/CopyNestCoreTests/{CaptureCoordinatorTests,ScreenRecordingDetectorTests,PasteboardAccessTests,NoticeActionsTests,NoticeDecisionTests,NoticeCenterTests,NoticeActionLogTokenTests}.swift*
*Prompt: Expand the ui-15 light plan into an implementation-ready plan: a CaptureCoordinator .ask defer gate (new content-free .accessUndecided skip + edge-triggered onClipboardAccessResolved seam, .deny unchanged, below-15.4 unchanged), a ScreenRecordingDetector injectable preflight + windowListProvider gating start() off the launch path to first panel open, two new never-suppressible .permission NoticeKinds (clipboardAccessNeeded/screenRecordingNeeded) with a metadata-only .permissionNeeded detail and three deep-link actions (reviewPermissions -> openSettings(to:.permissions), grantClipboardAccess -> one user-initiated read, openScreenRecordingSettings -> System Settings), the app-side dispatch, two metadata-only AppLog lines + the no-launch-prompt bootstrap invariant, deletion of the dead OnboardingView, and a headless-first test plan with the security-flagged red tests; no new entitlement/TCC.*
