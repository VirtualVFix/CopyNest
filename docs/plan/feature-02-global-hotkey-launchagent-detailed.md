# Feature 02 · Global hotkey + LaunchAgent — detailed implementation plan

**Track:** Feature  **Order:** 2  **Status:** Done (2026-06-09; see the light plan + PROGRESS.md)  **Depends on:** none
**Companion to:** [`feature-02-global-hotkey-launchagent.md`](feature-02-global-hotkey-launchagent.md)

> Implementation-ready plan. No code is written here. Every change site names the
> file + symbol. Reference reading: `docs/feature-implementation.md` §7,
> `docs/design.md` §7.4, `CLAUDE.md` §5 (version matrix), §6 (security), §7
> (comments/style), §8 (commits/license).

## 1. Overview — what is already done vs the gap

The light plan ([`feature-02…`](feature-02-global-hotkey-launchagent.md)) has three
steps. Verified against the code on this branch:

| Step | State | Evidence |
|---|---|---|
| 1. Register ⌥⌘V system-wide, route to panel-open | **Done** | `Sources/CopyNestUI/Hotkey/GlobalHotkey.swift` declares `KeyboardShortcuts.Name.showHistory` (default `.v` + `[.option, .command]`) and `GlobalHotkey.registerShowHistory(_:)` wires `KeyboardShortcuts.onKeyDown`. `AppDelegate.configureMenuBar()` calls `GlobalHotkey.registerShowHistory { [weak self] in self?.openPanel() }` (`Sources/CopyNestApp/AppDelegate.swift:111`). |
| 2. Register background lifecycle as a login item via `SMAppService` | **Gap — this plan** | No `SMAppService` / `ServiceManagement` reference exists anywhere under `Sources/`. `LSUIElement` is `true` in `Sources/CopyNestApp/Resources/Info.plist`; the app runs `.accessory` (`AppDelegate.applicationDidFinishLaunching`, line 34). |
| 3. Make the shortcut user-rebindable | **Deferred — evidence below** | The Keyboard tab (`Sources/CopyNestUI/Settings/SettingsView.swift`, `KeyboardTab`, lines 205–226) only renders read-only `LabeledRow` rows. No `KeyboardShortcuts.Recorder` anywhere. See §7. |

So the whole of this feature reduces to **step 2: login-item registration**, plus
the small surrounding wiring (a settings field, a General-tab toggle, and a
launch-time reconcile). Step 3 is recorded as deferred with its own follow-up note.

### Scope boundary (important)

`SMAppService.mainApp.register()` registers **the app itself** as a login item
(launch-at-login of the `.accessory` app). `docs/design.md` §7.4 and §design line
163 also describe a per-user **`SMAppService` LaunchAgent** for the capture
lifecycle. For this feature we implement **`SMAppService.mainApp`** (the login
item) only — it is the user-facing "Launch at login" promise and the `Done when`
criterion ("relaunches at login"). A separately-registered agent (`.agent(plistName:)`)
is a larger packaging change (ship + reference a bundled LaunchAgent plist) and is
explicitly **out of scope** here; note it as a future option, do not build it.

## 2. Module placement (decision)

**Put the login-item code in `CopyNestUI`, in a new `LoginItem/` group**, alongside
`Hotkey/GlobalHotkey.swift`.

Rationale:
- `ServiceManagement` is a platform (AppKit-era) framework. `CopyNestCore` is the
  testable, UI-free, platform-lifecycle-free layer (its types compile without
  AppKit; see `Settings.swift`, `ScreenCapturePolicy.swift`). Putting an
  `SMAppService` import in Core breaks that boundary.
- `GlobalHotkey.swift` is the established precedent for "a small `@MainActor`
  CopyNestUI lifecycle helper the app layer calls at launch." Login-item
  registration is the same shape, and the two are the same feature.
- The **pure decision logic** (`LoginItemController`) and the **fake manager** used
  to test it also live in `CopyNestUI` so the CopyNestUITests target can `@testable
  import CopyNestUI` them — matching where the prompt says these tests belong
  (`Tests/CopyNestUITests/`). `CopyNestUI` already imports cleanly into that target
  (`HistoryPanelViewModelTests.swift` does `@testable import CopyNestUI`).

New files (all GPL-headered, matching every existing source file's 4-line header):
- `Sources/CopyNestUI/LoginItem/LoginItemManaging.swift` — protocol + concrete `SMAppService` impl.
- `Sources/CopyNestUI/LoginItem/LoginItemController.swift` — pure reconcile logic.

(Two files keeps the OS-touching impl visually separate from the pure logic, the
same split `ScreenCapturePolicy` uses inside one file; two files is cleaner here
because the concrete impl needs `import ServiceManagement` while the controller does
not.)

## 3. macOS version gate (decision: no gate needed)

`SMAppService` is available **macOS 13.0+**. The deployment floor is **macOS 15**
(`Package.swift` line 8 `.macOS(.v15)`; `project.yml` `deploymentTarget.macOS:
"15.0"`; `Info.plist` `LSMinimumSystemVersion 15.0`). 15 ≥ 13, so `SMAppService` and
all of `register()` / `unregister()` / `status` are **unconditionally available**.

**No `if #available(macOS 13, *)` wrapper is required.** State this in a one-line
comment at the import so a future reader does not add a redundant gate. (Per
`CLAUDE.md` §5: gate only *newer-than-target* APIs.)

## 4. The `LoginItemManaging` / `LoginItemController` / `SMAppService` design

The crux is testability. `SMAppService.mainApp.register()` only succeeds from a
real, signed `.app` bundle; under `swift test` (unbundled) it throws
(`SMAppServiceErrorDomain`) or no-ops. So the OS call sits behind a protocol, and
the *decision logic* is a pure type tested with a fake. This mirrors
`ScreenCapturePolicy` exactly: a pure `resolve(...)` unit-tested deterministically,
with the OS-touching read (`ProcessInfo`/`UserDefaults`) kept thin and out of the
tested path. The test precedent is `Tests/CopyNestCoreTests/ScreenCapturePolicyTests.swift`.

### 4.1 Protocol — `LoginItemManaging`

`Sources/CopyNestUI/LoginItem/LoginItemManaging.swift`

```swift
import Foundation

/// Seam over the OS login-item API so the reconcile logic in
/// `LoginItemController` is testable with a fake. The real call
/// (`SMAppService.mainApp`) only works in a signed .app bundle; under
/// `swift test` it throws/no-ops, which the controller must tolerate.
@MainActor
public protocol LoginItemManaging {
    /// True when the app is currently registered to launch at login.
    /// Reads OS state; must not throw (an unknown/unbundled state reads false).
    var isEnabled: Bool { get }
    func register() throws
    func unregister() throws
}
```

Notes:
- `@MainActor`: `SMAppService` is main-thread-friendly and the controller is driven
  from the main actor (`AppDelegate`, SwiftUI toggle). Matches `GlobalHotkey`'s
  `@MainActor`. Keeps Swift 6 strict-concurrency quiet without `Sendable`
  gymnastics.
- `isEnabled` is a non-throwing computed property (maps `SMAppService.status ==
  .enabled`). Anything that is not `.enabled` (`.notRegistered`,
  `.notFound`, `.requiresApproval`) reads `false`. `requiresApproval` reading
  `false` is deliberate: it means "not effectively launching," and the reconcile
  will attempt `register()` again, which is the correct nudge.

### 4.2 Concrete impl — `SMAppServiceLoginItemManager`

Same file. Degrades gracefully when unbundled/unsigned, logs via OSLog with **no
clip content** (there is none in this path — the rule from `CLAUDE.md` §6 is upheld
trivially, and we keep it explicit).

```swift
#if canImport(ServiceManagement)
import ServiceManagement
import OSLog

/// `SMAppService.mainApp` is available macOS 13+; the deployment floor is macOS 15,
/// so no `if #available` gate is needed (CLAUDE.md §5).
@MainActor
public struct SMAppServiceLoginItemManager: LoginItemManaging {
    // Subsystem = bundle id, category names the area. No clipboard content is ever
    // logged here (there is none on this path); only registration outcomes.
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "login-item")

    public init() {}

    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func register() throws {
        try SMAppService.mainApp.register()
        Self.log.info("Login item registered.")
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
        Self.log.info("Login item unregistered.")
    }
}
#endif
```

- The `#if canImport(ServiceManagement)` guard matches the repo style of guarding
  AppKit/SwiftUI-only files (e.g. `GlobalHotkey.swift` uses `#if canImport(AppKit)`).
  `ServiceManagement` is present on macOS, so this compiles in the normal build.
- The concrete impl does **not** swallow errors itself — `register()`/`unregister()`
  rethrow. Graceful degradation (catching the unbundled/unsigned throw, no crash) is
  the **controller's** job (§4.3), so both the real path and the fake path exercise
  the same tolerance logic. This is the one subtle design choice; keep the catch in
  the controller, not split across both.

### 4.3 Pure logic — `LoginItemController`

`Sources/CopyNestUI/LoginItem/LoginItemController.swift`. No `ServiceManagement`
import; depends only on the protocol, so it compiles and tests anywhere.

```swift
import Foundation
import OSLog

/// Reconciles the desired "launch at login" flag against the OS login-item state.
/// Pure decision logic over a `LoginItemManaging`; tolerates a throwing manager
/// (unbundled/unsigned `swift test`, or a denied/managed login item) without
/// crashing. Unit-tested with a fake manager in CopyNestUITests.
@MainActor
public struct LoginItemController {
    private let manager: LoginItemManaging
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "login-item")

    public init(manager: LoginItemManaging) {
        self.manager = manager
    }

    /// Make the OS state match `enabled`. Idempotent: if already in the desired
    /// state, does nothing. Returns whether the resulting state matches the intent
    /// (false when a throw left it unchanged), so callers/tests can assert outcome
    /// without inspecting OS internals.
    @discardableResult
    public func reconcile(enabled: Bool) -> Bool {
        let already = manager.isEnabled
        if enabled == already { return true }
        do {
            if enabled { try manager.register() } else { try manager.unregister() }
            return true
        } catch {
            // Expected when unbundled/unsigned (swift test, `make run`) or when the
            // item is user-denied/MDM-managed. No clip content is involved; log the
            // outcome and carry on — never crash the app over a login item.
            Self.log.error("Login-item reconcile(enabled: \(enabled, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
```

Behaviour table (this is exactly what the tests below assert):

| `enabled` (flag) | `manager.isEnabled` (before) | Action taken | Return |
|---|---|---|---|
| true | false | `register()` | `true` (or `false` if it throws) |
| true | true | none (idempotent) | `true` |
| false | true | `unregister()` | `true` (or `false` if it throws) |
| false | false | none (idempotent) | `true` |
| either | mismatched | `register`/`unregister` **throws** | `false`, no crash |

## 5. `AppSettings.launchAtLogin` — the three sites + default

Add `public var launchAtLogin: Bool` to `AppSettings`
(`Sources/CopyNestCore/Models/Settings.swift`). The type's no-default memberwise
init means the addition must stay non-breaking exactly as the existing fields do.
Three edits, in field order, place it next to the other lifecycle/UX flags (put it
right after `autoPasteEnabled`, or at the end of the property list — pick one and be
consistent across all three sites; field order is what the memberwise init enforces).

**Site A — stored property** (struct body, near line 12 with the other `Bool`s):

```swift
public var launchAtLogin: Bool
```

**Site B — `init(from decoder:)`** (the `decodeIfPresent ?? fallback` block, ~lines
39–55). Old persisted settings that predate this key must keep loading, so use the
same pattern:

```swift
self.launchAtLogin = try c.decodeIfPresent(Bool.self, forKey: .launchAtLogin) ?? fallback.launchAtLogin
```

(`CodingKeys` is synthesized from the stored properties, so adding the property adds
the key automatically — no manual `CodingKeys` enum edit, consistent with the rest
of this struct.)

**Site C — memberwise `init(...)`** (~lines 58–94). The instruction is explicit:
**append the new parameter WITH a default value** so existing callers
(`AppSettings.default` aside, any test/call site that constructs `AppSettings`
positionally) keep compiling. The existing memberwise init has *no* defaults on its
params; adding one with a default is the non-breaking move and does not force the
other params to gain defaults (a trailing defaulted parameter is legal after
non-defaulted ones):

```swift
public init(
    maxItems: Int,
    ...
    watchedFolders: [WatchedFolder],
    launchAtLogin: Bool = false      // appended, defaulted → non-breaking
) {
    ...
    self.watchedFolders = watchedFolders
    self.launchAtLogin = launchAtLogin
}
```

> Trade-off note for the reviewer: a defaulted parameter in an otherwise
> all-required memberwise init is slightly inconsistent with the existing style
> (none are defaulted). It is the deliberate choice the task mandates and the only
> way to keep the positional init source-compatible. The alternative (no default,
> update every call site) is more churn for no safety gain.

**Site D — `.default`** (~lines 96–123). Add the value, matching the chosen default:

```swift
public static let `default` = AppSettings(
    ...
    watchedFolders: [],
    launchAtLogin: false
)
```

### 5.1 Chosen default: `false` (do **not** auto-add a login item)

**Default `launchAtLogin = false`.**

Argument (the task asks to pick and justify):
- *For `true`:* a clipboard manager that is not running captures nothing; the
  product is "useless if not running" between logins, so launch-at-login is the
  natural steady state.
- *For `false` (chosen):* silently installing a login item on first run is exactly
  the kind of surprise a **security-and-trust-first** product (the whole premise in
  `CLAUDE.md` §1 and §6) must not spring on the user. macOS 13+ surfaces every
  `SMAppService` login item in **System Settings → General → Login Items** and, on
  `requiresApproval`, can prompt — an item the user never asked for reads as
  malware-adjacent and erodes the trust the app is selling. The conservative,
  consent-first default wins, consistent with the "concealed-by-default mindset"
  and "conservative retention" rules in §6.
- **Make it a one-toggle, discoverable opt-in instead:** Onboarding (`OnboardingView`)
  and the General tab both present "Launch at login"; the user turns it on once and
  the controller registers it. This gets the steady-state benefit *with* consent.

Document this choice inline where `.default` sets it, one sentence, per §7 comment
style ("explain the *why*").

## 6. Wiring — change sites in the app layer

### 6.1 General-tab toggle (replace the disabled placeholder)

`Sources/CopyNestUI/Settings/SettingsView.swift`, `GeneralTab` (lines 35–71).
Today the first `Section` is a dead placeholder: three toggles bound to
`.constant(true)` inside a `.disabled(true)` section with the footer "Not yet
configurable." **Pull "Launch CopyNest at login" out of the disabled block and bind
it to the real setting:**

- Change `Toggle("Launch CopyNest at login", isOn: .constant(true))` →
  `Toggle("Launch CopyNest at login", isOn: $settings.launchAtLogin)` and move it
  above / outside the `.disabled(true)` section (leave the other two placeholders —
  "Show menu-bar icon", "Start panel in search-focused mode" — disabled, since they
  are still unbacked; adjust the footer so it only describes the still-disabled rows).

Because `SettingsView` writes through the `Binding` that `SettingsRoot`
(`Sources/CopyNestApp/CopyNestApp.swift:27`) maps to `delegate.update(settings:)`,
flipping the toggle calls `AppDelegate.update(settings:)`. That method must drive the
controller (next).

### 6.2 `AppDelegate.update(settings:)` — call the controller on change

`Sources/CopyNestApp/AppDelegate.swift`, `update(settings:)` (lines 43–48). It
currently fans the new settings to the poller/coordinator/watcher. Add: when
`launchAtLogin` changed, reconcile.

- Hold a `private let loginItems = LoginItemController(manager: SMAppServiceLoginItemManager())`
  on `AppDelegate` (initialise inline at the property, or in `bootstrap()`).
- In `update(settings:)`, compare the incoming flag to the previous value and call
  `loginItems.reconcile(enabled: settings.launchAtLogin)`. Comparing avoids
  re-hitting the OS on unrelated settings writes (the method runs on every settings
  change). `reconcile` is itself idempotent, so an unconditional call is also
  acceptable; prefer the compare to keep OS calls minimal (the §6 "minimal reads"
  spirit). Capture the old value before `self.settings = settings`.

### 6.3 `AppDelegate.bootstrap()` — reconcile on launch

`Sources/CopyNestApp/AppDelegate.swift`, end of `bootstrap()` (after
`configureMenuBar()`, ~line 94). On every launch, make the OS login-item state match
the persisted flag:

```swift
loginItems.reconcile(enabled: settings.launchAtLogin)
```

Why reconcile on launch and not just on toggle:
- Self-heals drift: the user may have removed the item in System Settings, or a
  prior `register()` happened while unbundled and silently failed. Re-asserting the
  intent each launch keeps OS state and the stored flag consistent.
- It is the closest unit-tested behaviour to the manual "relaunch at login"
  acceptance step (§9): the same `reconcile(enabled:)` path the tests cover is what
  runs at boot.

Note `settings` here is whatever was loaded into `AppDelegate.settings` (it is
`@Published var settings: AppSettings = .default` on line 17). If/when persisted
settings load replaces `.default` at boot, this reconcile picks up the loaded value;
with the current `.default` (where `launchAtLogin == false`) it is a harmless no-op
on a clean install, which is correct.

## 7. Keyboard-tab rebinding status — **deferred** (with evidence)

Step 3 of the light plan ("make the shortcut user-rebindable") is **not satisfied**
and is deferred, not built, in this feature.

Evidence:
- `Sources/CopyNestUI/Settings/SettingsView.swift`, `KeyboardTab` (lines 205–226)
  renders only static `LabeledRow("Open history panel", value: "⌥⌘V")` rows —
  read-only text, no control.
- There is **no `KeyboardShortcuts.Recorder`** anywhere in `Sources/` (the
  `KeyboardShortcuts` package ships a SwiftUI `Recorder` view that binds to a
  `KeyboardShortcuts.Name`; it is unused).
- The mechanism is, however, already half-built and cheap to finish later:
  `KeyboardShortcuts.Name.showHistory` (`GlobalHotkey.swift:12`) is declared with a
  default and `KeyboardShortcuts` persists user rebindings automatically. Dropping a
  `KeyboardShortcuts.Recorder(for: .showHistory)` into `KeyboardTab` is the entire
  change; `GlobalHotkey.registerShowHistory` already reacts to whatever binding is
  current.

Recommendation: record a one-line follow-up ("Keyboard tab: replace the static
`⌥⌘V` `LabeledRow` with `KeyboardShortcuts.Recorder(for: .showHistory)`") and keep
this feature focused on the login item. Rebinding is a UI-only follow-up with no
security surface.

## 8. Test plan (CopyNestUITests, fake manager)

Tests live in `Tests/CopyNestUITests/` (the target that `@testable import
CopyNestUI`; precedent `HistoryPanelViewModelTests.swift`). Add a new file
`Tests/CopyNestUITests/LoginItemControllerTests.swift` (GPL header, `@MainActor`
`XCTestCase`, mirroring `ScreenCapturePolicyTests` structure). No OS call is exercised
— a fake `LoginItemManaging` records calls and can be told to throw.

**Fake (in the test file):**

```swift
@MainActor
final class FakeLoginItemManager: LoginItemManaging {
    var enabled: Bool
    var throwOnRegister = false
    var throwOnUnregister = false
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0

    init(enabled: Bool) { self.enabled = enabled }

    var isEnabled: Bool { enabled }

    struct Boom: Error {}
    func register() throws {
        registerCalls += 1
        if throwOnRegister { throw Boom() }
        enabled = true
    }
    func unregister() throws {
        unregisterCalls += 1
        if throwOnUnregister { throw Boom() }
        enabled = false
    }
}
```

**Cases** (each asserts call counts + final `isEnabled` + `reconcile` return):

| # | Test | Setup | Assert |
|---|---|---|---|
| 1 | `testFlagOnRegistersWhenDisabled` | fake `enabled:false` | `reconcile(enabled:true)` → returns `true`, `registerCalls == 1`, `unregisterCalls == 0`, `isEnabled == true` |
| 2 | `testFlagOffUnregistersWhenEnabled` | fake `enabled:true` | `reconcile(enabled:false)` → `true`, `unregisterCalls == 1`, `registerCalls == 0`, `isEnabled == false` |
| 3 | `testIdempotentWhenAlreadyEnabled` | fake `enabled:true` | `reconcile(enabled:true)` → `true`, `registerCalls == 0`, `unregisterCalls == 0` (no OS call when already in desired state) |
| 4 | `testIdempotentWhenAlreadyDisabled` | fake `enabled:false` | `reconcile(enabled:false)` → `true`, both call counts `0` |
| 5 | `testThrowingRegisterToleratedNoCrash` | fake `enabled:false`, `throwOnRegister = true` | `reconcile(enabled:true)` → returns **`false`**, `registerCalls == 1`, `isEnabled == false`, test reaches the assertion (no crash/`fatalError`) |
| 6 | `testThrowingUnregisterTolerated` | fake `enabled:true`, `throwOnUnregister = true` | `reconcile(enabled:false)` → `false`, `unregisterCalls == 1`, `isEnabled == true` |

Cases 1–2 are flag-on-registers / flag-off-unregisters; 3–4 are idempotence; 5–6 are
the throwing-manager tolerance the unbundled `swift test` path depends on. This is
the security-relevant coverage: the app must never crash because a login item could
not be set, and must not register when the user did not ask.

**`AppSettings.launchAtLogin` coverage** (CopyNestCoreTests is fine for these, since
they touch only `CopyNestCore`; or fold into an existing settings test if one is
added): a round-trip `Codable` test proving (a) encoding then decoding preserves
`launchAtLogin`, and (b) decoding a JSON blob that **omits** `launchAtLogin` yields
`AppSettings.default.launchAtLogin` (`false`) — i.e. the `decodeIfPresent ?? fallback`
back-compat path. This guards the non-breaking-settings invariant from §5.

Run: `swift test` (or `make test`); for just this area
`swift test --filter LoginItemControllerTests`.

## 9. Verification plan

**Proven by unit tests (`swift test`):**
- The reconcile decision matrix end to end (register/unregister/idempotent/throwing)
  via the fake — §8 cases 1–6.
- Settings back-compat: `launchAtLogin` survives a Codable round-trip and defaults to
  `false` when absent.
- Baseline stays green: `swift build` + `swift test` both pass (build confirmed green
  on this branch before the change).

**Needs UI automation (the `copynest-ui-automation` skill / a signed run):**
- The **hotkey-from-another-app** done-criterion ("⌥⌘V opens the panel while any app
  is frontmost"). This is *step 1*, already implemented; verify it still holds by
  building/launching the app, focusing a different app, pressing ⌥⌘V, and screenshotting
  the panel. Not a unit test (global hotkey delivery needs a real GUI session and the
  registered Carbon hotkey).
- The General-tab toggle reflects and writes state: open Settings, flip "Launch at
  login," confirm no crash and (in a signed bundle) that the item appears under
  System Settings → General → Login Items.

**Manual-only, in a signed `.app` after logout/login (state honestly):**
- **"Relaunch at login" cannot be unit-tested or fully UI-automated.**
  `SMAppService.mainApp.register()` only takes effect in a properly signed, bundled
  `.app`; under `swift test` and `make run` (unbundled) it throws/no-ops by design.
  The true acceptance step is: build the signed app via the Xcode project (`make
  project` → CopyNest scheme, `DEVELOPMENT_TEAM` set), enable "Launch at login",
  **log out and back in**, and confirm CopyNest relaunches as a menu-bar item. Record
  this as a **manual acceptance step** in the PR/test notes — it is the one
  done-criterion no automated harness in this repo can assert.
- Optional sanity: with the signed app registered, toggling the setting off and
  confirming the Login Items entry disappears.

## 10. Done-criteria checklist

- [ ] `AppSettings.launchAtLogin: Bool` added at all four sites (stored prop,
      `init(from:)` with `decodeIfPresent ?? fallback`, memberwise init **defaulted**,
      `.default`); default is **`false`** with an inline one-line rationale.
- [ ] Old settings JSON without the key still decodes (covered by a round-trip test).
- [ ] `LoginItemManaging` protocol + `SMAppServiceLoginItemManager` concrete impl in
      `Sources/CopyNestUI/LoginItem/`, `#if canImport(ServiceManagement)`-guarded, no
      `if #available` gate (with the one-line "13+, floor is 15" comment), OSLog with
      no clip content.
- [ ] `LoginItemController.reconcile(enabled:)` is pure over the protocol, idempotent,
      and tolerates a throwing manager without crashing (catches, logs, returns `false`).
- [ ] General-tab "Launch at login" toggle bound to `$settings.launchAtLogin` and
      pulled out of the `.disabled(true)` placeholder block.
- [ ] `AppDelegate.update(settings:)` reconciles on a change to the flag;
      `AppDelegate.bootstrap()` reconciles once on launch.
- [ ] CopyNestUITests: §8 cases 1–6 with the fake manager all pass.
- [ ] `swift build` and `swift test` green.
- [ ] Keyboard-tab rebinding explicitly **deferred** with a recorded follow-up (not
      built); evidence in §7.
- [ ] Manual acceptance noted in the PR: signed bundle, toggle on, logout/login →
      CopyNest relaunches at login (the one criterion that is manual-only).
- [ ] New files carry the GPL-3.0-or-later header (4-line block matching existing
      sources); commit scoped to this feature, message explains the *why* (§8 of
      `CLAUDE.md`); no debug-only escape hatch introduced (none needed here).

---

*Generated: 2026-06-09*
*Based: feature-02-global-hotkey-launchagent.md, docs/feature-implementation.md §7, docs/design.md §7.4, CLAUDE.md §5/§6/§7/§8, Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestApp/CopyNestApp.swift, Sources/CopyNestUI/Hotkey/GlobalHotkey.swift, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestUI/MenuBar/MenuBarController.swift, Sources/CopyNestCore/Models/Settings.swift, Sources/CopyNestCore/Security/ScreenCapturePolicy.swift, Tests/CopyNestCoreTests/ScreenCapturePolicyTests.swift, Tests/CopyNestUITests/HistoryPanelViewModelTests.swift, Package.swift, Info.plist*
*Prompt: Write a detailed, implementation-ready plan for feature-02 (global hotkey + LaunchAgent) — the SMAppService login-item gap, testable via a LoginItemManaging seam + pure LoginItemController, with the launchAtLogin settings addition, General-tab toggle, test plan, and verification plan. Plan only, no source changes.*
