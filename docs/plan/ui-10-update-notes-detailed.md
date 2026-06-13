# UI 10 · Update notes: detailed implementation plan

**Track:** UI  **Order:** 17  **Status:** Done* (2026-06-13; user live pass pending)  **Depends on:** ui-08 (`MenuBarIconState.updateAvailable` modeled-but-never-set; the popover's "What's New" entry HIDDEN; `MenuBarController.updateState`; the `ScreenCapturePolicy` precedent), ui-01/infra-01/feature-02 (the `AppSettings` field-addition pattern + `SettingsStore`), ui-09 (Settings is a `NavigationSplitView`; the General section is `GeneralTab`)
**Companion to:** `docs/plan/ui-10-update-notes.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (9a216e3). It names the exact files, the
pure version-compare decision, the `ReleaseNotes` Codable + its injectable loader, the resource
bundling in BOTH build systems, the What's New window, and the ui-08 badge/menu activation. One
sentence frames the design: **a pure `UpdateNotesDecision` answers two questions from
`(currentVersion, lastSeenVersion?, showUpdateNotesOnLaunch, hasNotesForCurrent)` -- "auto-show
the notes now?" and "is there an unseen badge?" -- while `lastSeenVersion` lives in its own tiny
UserDefaults store (app-version state, not user preference), the notes ship as one bundled
`release-notes.json` read through an injectable loader, and viewing the notes writes
`lastSeenVersion = current`, which clears both the menu-bar sparkle and the What's New
emphasis.** This is a low-security-surface feature: no network, no clipboard content, no
new entitlement, a read-only bundled file; the only real care is getting the version compare
right and not greeting a fresh install with a changelog.

## Overview

What exists at HEAD that this plan builds on:

- **ui-08 left two seams dark, waiting for exactly this plan.** `MenuBarIconState.updateAvailable`
  is a real enum case mapped to an indigo sparkle badge (`MenuBarIconState.swift`), but
  `MenuBarController.updateAvailable` is a `private var ... = false` "ui-10 stub; never set true
  in v1" (`MenuBarController.swift:38`) with no setter. The popover (`MenuBarPopoverContent.swift`)
  deliberately OMITS a "What's New" entry (the ui-07 hidden-not-disabled rule: an entry whose
  backing feature does not exist is hidden, not shown disabled). THIS PLAN adds the setter, the
  menu entry, and the trigger that drives both.
- `MenuBarController.updateState(itemCount:paused:syncStatus:isLocked:lastClip:isMaskedForRecording:cloudStatusText:)`
  is the one feed the app uses to push menu-bar state; it recomputes the icon via the pure
  `MenuBarIconState.resolve(...)`. The `updateAvailable` flag is the one input `resolve` reads
  that nothing currently sets. The clean seam is a new parameter on `updateState` (or a dedicated
  `setUpdateAvailable(_:)`); this plan adds the flag to the existing feed (decision 6).
- `AppDelegate.refreshMenuBarCount()` already assembles the full `updateState` call on launch,
  after every capture, and on popover-open. It is the natural place to also compute "notes
  unseen" and pass it through. `AppDelegate.bootstrap()` already has a launch tail
  (`refreshMenuBarCount()` is the last line); the launch-time version check slots in there.
- `AppDelegate.showAbout()` and `openSettings()` show the window pattern: build an
  `NSWindow(contentViewController: NSHostingController(rootView:))`, set a title/styleMask, retain
  it in a `private var`, `makeKeyAndOrderFront`. `openSettings` additionally flips the activation
  policy to `.regular` while up and back to `.accessory` on close (an `.accessory` app's windows
  won't become key otherwise). The What's New window reuses this exact shape.
- `AppSettings` (`Settings.swift`) is the established field-addition pattern: append to the
  memberwise init WITH a default, decode via `decodeIfPresent ?? fallback`, add to `.default`.
  `SettingsStore` JSON-encodes `AppSettings` to UserDefaults under `ai.copynest.settings.v1`.
  `lastSeenVersion` does NOT belong in `AppSettings` (decision 1): it is app-version state the app
  writes for itself, not a preference the user tunes, and mixing it in would have the settings
  round-trip tests assert on a value that changes every release. It gets its own one-key
  `UpdateNotesStore` (the same UserDefaults-string shape as the `.v1` settings key).
- ui-09 made Settings a `NavigationSplitView`; `GeneralTab` (`SettingsView.swift:123`) is the
  General section. The `showUpdateNotesOnLaunch` toggle + "Never show update notes again" go here
  (decision 4), next to "Launch CopyNest at login".
- `CopyNestCore` has NO `resources:` block today (`Package.swift`), so adding
  `release-notes.json` there is the clean path: SPM generates a `Bundle.module` for the target,
  and `project.yml` already pulls `CopyNestCore` as a PACKAGE PRODUCT, so the resource bundle
  travels into the signable `.app` automatically (decision 2, the critical bundling subtlety).
- `Info.plist` sets `CFBundleShortVersionString = 0.1.0` / `CFBundleVersion = 1`. No code reads
  either today; the decision reads `Bundle.main.infoDictionary?["CFBundleShortVersionString"]`.

The binding rules this plan inherits:

- **ui-07 hidden-not-disabled:** "What's New" appears in the popover only once it has a backing
  feature; this plan adds it (no longer hidden). It is never shown disabled.
- **ui-08 pure-seam discipline:** `MenuBarController` can't be constructed under `swift test` (a
  real `NSStatusItem`), so all the testable logic lives in pure seams. The version-compare
  decision and the `ReleaseNotes` loader are pure/injectable; the window and the icon flip are the
  impure edges, review/live verified.
- **infra-01/feature-02 settings pattern:** a new `AppSettings` field is appended + defaulted +
  `decodeIfPresent`-decoded; `SettingsStore` persists it for free.
- **CLAUDE.md §6 telemetry:** nothing about the update check leaves the device; no content is
  logged. (Trivially satisfied here -- the notes are static bundled strings and the only state is
  a version number.)

### The seven decisions, locked

1. **`lastSeenVersion` lives in a tiny `UpdateNotesStore` (a UserDefaults string), NOT in
   `AppSettings`.** It is app-version state the app writes for itself when the user views the
   notes, not a user-tunable preference. Putting it in `AppSettings` would (a) make the settings
   round-trip/back-compat tests assert on a field that changes every release, (b) sync it to
   iCloud later (feature-12 syncs `AppSettings`) for no reason, and (c) conflate "what the user
   chose" with "where the app last left off". `UpdateNotesStore` mirrors `SettingsStore`'s shape
   exactly: a `UserDefaults`-injectable struct with `lastSeenVersion: String?` get/set under
   `ai.copynest.lastSeenVersion.v1` (the `.v1` suffix is the same future-bump hedge). The
   `showUpdateNotesOnLaunch` BOOL, by contrast, IS a user preference and DOES go in `AppSettings`
   (decision 4) -- the split is "preference in AppSettings, app-version bookkeeping in its own
   key". Rejected: a second key inside the settings JSON blob (couples bookkeeping to the
   settings schema); a Keychain entry (a version number is not a secret; Keychain is for the
   master key only, CLAUDE.md §6).

2. **A pure `UpdateNotesDecision` is THE core, and a FRESH install does not pop.**
   `UpdateNotesDecision.evaluate(currentVersion:lastSeenVersion:showOnLaunch:hasNotesForCurrent:)
   -> Outcome` where `Outcome` carries `autoShow: Bool`, `badge: Bool`, and
   `storeSilently: Bool`. The rules, locked:
   - **Fresh install (`lastSeenVersion == nil`): never auto-show, never badge, but
     `storeSilently = true`.** A first-run user is greeted by onboarding, not a changelog; popping
     "what's new since a version you never ran" is nonsense. The app silently writes
     `lastSeenVersion = current` so the NEXT real advance is the first one that pops.
   - **Version advanced (`compare(current, lastSeen) == .orderedDescending`) AND
     `hasNotesForCurrent`:** `badge = true` always; `autoShow = showOnLaunch`. The flag gates only
     the auto-popup; the badge + menu entry persist regardless until viewed (the done-criterion).
   - **Equal (`current == lastSeen`):** nothing. No badge, no auto-show, no store.
   - **Downgrade (`current < lastSeen`, e.g. a rollback):** nothing auto-shows and no badge; the
     plan does NOT pop notes for a version the user already saw a newer one of. `storeSilently`
     stays false (don't rewrite `lastSeenVersion` downward -- leave the high-water mark; a
     re-upgrade then compares against the higher value and correctly does nothing, which is the
     right "you already saw 0.3" behavior). Documented as a deliberate edge in Risks.
   - **No notes for the current version (`hasNotesForCurrent == false`) on an advance:** no badge,
     no auto-show, but `storeSilently = true` (advance the marker so we don't keep re-checking a
     version that simply has no entry). Never show an empty What's New.
   The decision is pure and total; the test matrix (below) pins every branch.

3. **The version compare is a small semver-ish numeric compare, unit-tested as its own seam.**
   `Version.compare(_ a: String, _ b: String) -> ComparisonResult` (a free function or a tiny
   `Version` value). Split each string on `"."`, parse each component as `Int` (a non-numeric or
   missing component reads as `0`), compare component-by-component, and treat a SHORTER version as
   zero-padded so `"1.0"` == `"1.0.0"` < `"1.0.1"` < `"1.2"`. This matches the
   `CFBundleShortVersionString` shape (`MAJOR.MINOR.PATCH`, sometimes `MAJOR.MINOR`). It does NOT
   handle pre-release tags (`1.0.0-beta`) -- the bundle string never carries them, and a stray
   non-numeric component degrading to `0` is safe (it just compares as that position being
   lowest). The compare is the one piece most likely to have an off-by-one; it is tested
   exhaustively in isolation (decision drives correctness through it).

4. **`AppSettings.showUpdateNotesOnLaunch` (default true); the General-section "Never show update
   notes again" checkbox sets it false.** The field is appended to `AppSettings` via the
   established pattern (memberwise default `true`, `decodeIfPresent ?? fallback`, in `.default`).
   The General tab gains a small "Updates" section with a single toggle. Per the ux #13 copy
   ("Off only suppresses the auto-popup, nothing else"), turning it off stops the launch popup but
   keeps the menu entry and the badge until the current notes are viewed -- which is exactly what
   the decision already encodes (the badge is independent of `showOnLaunch`). The checkbox label
   reads as opt-OUT ("Never show update notes again" = the toggle is OFF), so it binds to the
   inverse of the stored bool; specify the binding in Step 6 so the implementer doesn't invert it.

5. **The "viewed" transition writes `lastSeenVersion = current` ON SHOW, not on close.** The
   moment the What's New window is presented, the user has been given the notes; that is when the
   badge should clear. Writing on close would leave the sparkle lit if the user opens and
   dismisses via ⌘W vs the button, and would re-pop on the next launch if they closed without a
   clean "Got it". On show: `updateNotesStore.lastSeenVersion = currentVersion`, then re-feed the
   menu bar (`refreshMenuBarCount()`) so the sparkle + menu emphasis clear immediately. The window
   still has a "Continue"/close button (ux #13's "Continue"), but it is just a dismiss; the marker
   is already written. (Auto-show on launch counts as a show: the auto-popup writes the marker
   too, so a user who lets it pop and closes it is not re-greeted next launch.)

6. **ui-08 activation: the "notes unseen" flag flows through the EXISTING `updateState` feed, and
   the popover un-hides "What's New".** `MenuBarController.updateState` gains one parameter,
   `updateAvailable: Bool`, stored into the existing `private var updateAvailable` (the ui-08 stub
   field) and fed to `resolve(...)`, so the sparkle lights with zero new icon code (ui-08 already
   maps the case). `MenuBarPopoverModel` gains `updateAvailable: Bool`;
   `MenuBarPopoverContent` renders the "What's New" command row ONLY when `model.updateAvailable`
   (it stays hidden when there is nothing new -- still hidden-not-disabled, just now driven by a
   real flag instead of a hard-coded omission), sending a new `MenuBarController.Action.whatsNew`
   up. `AppDelegate.refreshMenuBarCount()` computes the flag once
   (`updateNotesController.hasUnseenNotes`) and passes it into `updateState`; the
   `configureMenuBar` action switch gains `case .whatsNew: self.showWhatsNew()`. A dedicated
   `setUpdateAvailable(_:)` was considered and rejected: `updateState` is already the one feed
   called on launch/capture/popover-open/lock/unlock/pause, so the flag rides it for free and
   can't go stale relative to the other fields; a separate setter would be a second path to keep
   in sync.

7. **v1 ships ONE surface, the window (A), used both as the auto-popup and the menu-triggered
   form. The popover form (B) and the panel banner (C) are DEFERRED.** ux #13 shows three forms
   of the same notes; the window is the default and the clearest read. Shipping the window as both
   the launch auto-show and the What's New menu target is one surface reused -- no extra cost. The
   distinct compact popover (B) and the in-panel banner (C) add a second and third rendering of
   the same data for marginal benefit and are explicitly out of scope for v1 (named in
   Non-goals). The window is a plain content window; it shows NO clipboard content (only bundled
   release-note strings), so it does NOT need the `ScreenCapturePolicy` exclusion the panel and
   popover require -- stated plainly in the security note so a reviewer doesn't flag its absence.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Updates/ReleaseNotes.swift` **(new)** | `ReleaseNotes` Codable (version -> `{ features: [String], fixes: [String] }`) + `ReleaseNotesLoader` with `init(data:)` for tests and a `Bundle.module` convenience for production; `notes(for:)` lookup; malformed-JSON-degrades-to-empty |
| `Sources/CopyNestCore/Updates/UpdateNotesDecision.swift` **(new)** | the pure `Version.compare` + `UpdateNotesDecision.evaluate(...) -> Outcome`: THE unit-tested core |
| `Sources/CopyNestCore/Storage/UpdateNotesStore.swift` **(new)** | the tiny `lastSeenVersion` UserDefaults store (the `SettingsStore` shape, key `ai.copynest.lastSeenVersion.v1`) |
| `Sources/CopyNestCore/Resources/release-notes.json` **(new)** | the bundled notes (the v0.1 first entry; decision 2) |
| `Sources/CopyNestCore/Models/Settings.swift` | `showUpdateNotesOnLaunch: Bool` (default true) via the field-addition pattern (init param + `decodeIfPresent` + `.default`) |
| `Sources/CopyNestUI/Updates/WhatsNewView.swift` **(new)** | the SwiftUI What's New window body (ux #13 form A): title + version line, New features ABOVE Fixes, the opt-out checkbox, a Continue/close button; renders from a passed `ReleaseNotes.Entry` value |
| `Sources/CopyNestUI/MenuBar/MenuBarController.swift` | `updateState` gains `updateAvailable: Bool` (stored to the existing stub field, fed to `resolve`); `MenuBarPopoverModel` gains `updateAvailable`; `MenuBarPopoverContent` renders the "What's New" row when set; new `Action.whatsNew` |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | `GeneralTab` gains an "Updates" section with the "Never show update notes again" checkbox bound to `!settings.showUpdateNotesOnLaunch` |
| `Sources/CopyNestApp/AppDelegate.swift` | an `UpdateNotesController` value (or inline) holding the loader + store + current version; `runUpdateNotesCheckAtLaunch()` in the `bootstrap` tail; `showWhatsNew()` (build/retain the window, write `lastSeenVersion` on show, re-feed the menu bar); `refreshMenuBarCount()` passes `updateAvailable: updateNotes.hasUnseenNotes`; the `configureMenuBar` switch gains `case .whatsNew` |
| `Package.swift` | `CopyNestCore` target gains `resources: [.process("Resources/release-notes.json")]` (the SPM bundle) |
| `project.yml` | NO `sources` change (the resource rides the `CopyNestCore` package product); a one-line comment noting the notes ship via the package bundle, not a copied app resource |
| `docs/ui-design.md` §14 / §5.1 | row 13 PLANNED -> SHIPPED (window form; popover/banner deferred); §5.1 update-badge note: now driven by unseen notes, no longer a stub |
| `docs/feature-implementation.md` §10 / §2 / §9 | "Update notes" rows -> Shipped (window form; B/C deferred); the §9 popover "What's New hidden until ui-10" note flips to "shown when unseen notes exist" |
| `Tests/CopyNestCoreTests/UpdateNotesDecisionTests.swift` **(new)** | the decision matrix + the `Version.compare` edge cases |
| `Tests/CopyNestCoreTests/ReleaseNotesTests.swift` **(new)** | the loader with injected data (valid, missing-version, malformed-JSON-degrades), the features-above-fixes shape, and a test loading the REAL bundled file via `Bundle.module` |
| `Tests/CopyNestCoreTests/UpdateNotesStoreTests.swift` **(new)** | the store round-trip (nil -> set -> read) on an injected `UserDefaults(suiteName:)` |

Untouched on purpose: `MenuBarIconState.swift` (the `updateAvailable` case + sparkle mapping
already exist from ui-08; this plan only SETS the flag, it does not change the mapping),
`SettingsStore.swift` (`showUpdateNotesOnLaunch` rides the existing `AppSettings` JSON;
`lastSeenVersion` gets its OWN store, not this one), the capture/store/crypto layers (no clipboard
content, no decrypt, no new query), `ScreenCapturePolicy`/`PanelWindow` (the What's New window
shows no clipboard content, so no capture exclusion is needed -- decision 7).

## Implementation steps

### Step 1: `ReleaseNotes.swift` (the model + injectable loader)

`Sources/CopyNestCore/Updates/ReleaseNotes.swift`, GPL header. The model is a plain Codable; the
loader is injectable (`init(data:)` for tests, `Bundle.module` for production) so `swift test`
never touches the real bundle by accident.

```swift
import Foundation

/// The bundled release notes: a map of version string -> that version's entry. Features
/// render ABOVE fixes everywhere (the product goal). Plain Codable over a small JSON file
/// shipped read-only in the app bundle; no network, no clipboard content, nothing secret.
public struct ReleaseNotes: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let features: [String]
        public let fixes: [String]
        /// Optional human label for the window header ("June 2026"); the version string is
        /// always available from the key, so this is cosmetic and may be absent.
        public let date: String?

        public init(features: [String], fixes: [String], date: String? = nil) {
            self.features = features
            self.fixes = fixes
            self.date = date
        }
    }

    /// Keyed by CFBundleShortVersionString value, e.g. "0.1.0".
    public let versions: [String: Entry]

    public func entry(for version: String) -> Entry? { versions[version] }
}

/// Loads `ReleaseNotes` from injected bytes (tests) or the Core bundle (production). The
/// loader degrades a missing/corrupt file to EMPTY notes rather than throwing: a broken
/// notes file must never crash launch or pop an error -- it just means "no What's New".
public struct ReleaseNotesLoader: Sendable {
    public let notes: ReleaseNotes

    /// Test/explicit seam: decode from bytes. Malformed JSON -> empty notes (no throw).
    public init(data: Data) {
        self.notes = (try? JSONDecoder().decode(ReleaseNotes.self, from: data))
            ?? ReleaseNotes(versions: [:])
    }

    /// Production: read `release-notes.json` from the CopyNestCore bundle. A missing
    /// resource (should never happen once bundled) -> empty notes.
    public init(bundle: Bundle = .module, resource: String = "release-notes", ext: String = "json") {
        guard let url = bundle.url(forResource: resource, withExtension: ext),
              let data = try? Data(contentsOf: url) else {
            self.notes = ReleaseNotes(versions: [:])
            return
        }
        self.init(data: data)
    }
}
```

Notes the implementer should not re-litigate: the loader does not throw -- a broken notes file
degrades to "no notes" (no badge, no popup), it never blocks launch. `Bundle.module` is the SPM
target's generated bundle (Step 8 adds the resource so `.module` exists). The model carries no
ordering field for features-vs-fixes because the VIEW always renders `features` then `fixes`; the
JSON lists them within each array in author order.

### Step 2: `UpdateNotesDecision.swift` (the pure core + version compare)

`Sources/CopyNestCore/Updates/UpdateNotesDecision.swift`. Everything here is pure and total; this
is the seam the matrix test pins.

```swift
import Foundation

/// Numeric, dotted version compare for CFBundleShortVersionString values ("1.0", "1.0.1",
/// "1.2"). Splits on ".", parses each component as Int (non-numeric or missing -> 0), and
/// zero-pads the shorter side, so "1.0" == "1.0.0" < "1.0.1" < "1.2". No pre-release tags
/// (the bundle string never carries them). Pure; the edge cases are unit-tested directly.
public enum Version {
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let lhs = components(a), rhs = components(b)
        for i in 0..<max(lhs.count, rhs.count) {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func components(_ v: String) -> [Int] {
        v.split(separator: ".").map { Int($0) ?? 0 }
    }
}

/// The pure update-notes core: from the version state + the launch preference + whether the
/// current version even has notes, decide whether to auto-show, whether to badge, and whether
/// to silently advance the stored marker. No I/O; the app performs the side effects.
public enum UpdateNotesDecision {
    public struct Outcome: Equatable {
        /// Pop the What's New window now (launch auto-show).
        public let autoShow: Bool
        /// Light the menu-bar sparkle + show the What's New menu entry.
        public let badge: Bool
        /// Write lastSeenVersion = current WITHOUT showing anything (fresh install, or an
        /// advance to a version that has no notes): advance the marker so we don't re-check.
        public let storeSilently: Bool
    }

    public static func evaluate(
        currentVersion: String,
        lastSeenVersion: String?,
        showUpdateNotesOnLaunch: Bool,
        hasNotesForCurrent: Bool
    ) -> Outcome {
        // Fresh install: onboarding greets the user, not a changelog. Silently set the marker
        // so the FIRST real advance later is the first one that pops.
        guard let lastSeen = lastSeenVersion else {
            return Outcome(autoShow: false, badge: false, storeSilently: true)
        }
        switch Version.compare(currentVersion, lastSeen) {
        case .orderedDescending:
            guard hasNotesForCurrent else {
                // Advanced, but this version has no notes entry: don't show an empty What's
                // New; advance the marker so we stop re-checking it.
                return Outcome(autoShow: false, badge: false, storeSilently: true)
            }
            // The flag gates ONLY the auto-popup; the badge + menu entry persist until viewed.
            return Outcome(autoShow: showUpdateNotesOnLaunch, badge: true, storeSilently: false)
        case .orderedSame, .orderedAscending:
            // Equal: already seen. Downgrade/rollback: don't pop a version they saw a newer
            // one of, and don't rewrite the marker downward (keep the high-water mark).
            return Outcome(autoShow: false, badge: false, storeSilently: false)
        }
    }
}
```

Notes: `hasNotesForCurrent` is computed by the app from `ReleaseNotesLoader.notes.entry(for:) !=
nil`, kept OUT of the pure decision so the decision needs no `ReleaseNotes` dependency and the
matrix test drives it as a plain bool. The downgrade branch intentionally returns
`storeSilently: false` (Risks item 1 explains the high-water-mark choice).

### Step 3: `UpdateNotesStore.swift` (the lastSeenVersion home)

`Sources/CopyNestCore/Storage/UpdateNotesStore.swift`, mirroring `SettingsStore` exactly.

```swift
import Foundation

/// Persists ONLY `lastSeenVersion` -- the version whose notes the user has seen. This is
/// app-version bookkeeping the app writes for itself, NOT a user preference, so it lives in
/// its own key rather than in AppSettings (which the settings round-trip tests assert on and
/// which feature-12 will sync to iCloud). No clipboard content, nothing secret. The `.v1`
/// suffix lets a future schema change orphan the old value cleanly.
public struct UpdateNotesStore {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "ai.copynest.lastSeenVersion.v1") {
        self.defaults = defaults
        self.key = key
    }

    /// nil = never recorded (fresh install). The decision treats nil as "don't pop, store now".
    public var lastSeenVersion: String? {
        get { defaults.string(forKey: key) }
        nonmutating set {
            if let newValue { defaults.set(newValue, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }
}
```

### Step 4: `Settings.swift` (the one new field)

Append `showUpdateNotesOnLaunch` via the established non-breaking pattern (the feature-02 /
back-compat rule). Three touch points:

```swift
// 1. The stored property, near the other view/behavior flags:
public var showUpdateNotesOnLaunch: Bool

// 2. init(from:): decode with the fallback (an older settings blob has no key -> true):
self.showUpdateNotesOnLaunch =
    try c.decodeIfPresent(Bool.self, forKey: .showUpdateNotesOnLaunch) ?? fallback.showUpdateNotesOnLaunch

// 3. The memberwise init param (appended, defaulted true) + the assignment, and `.default`:
showUpdateNotesOnLaunch: Bool = true
...
self.showUpdateNotesOnLaunch = showUpdateNotesOnLaunch
...
// in `.default`:
showUpdateNotesOnLaunch: true   // the notes pop on an upgrade by default; opt-out in General
```

The existing `AppSettings` back-compat tests cover this for free (an old blob missing the key
decodes to the default); add one explicit round-trip assertion if the suite has a per-field
pattern.

### Step 5: `WhatsNewView.swift` (the window body, ux #13 form A)

`Sources/CopyNestUI/Updates/WhatsNewView.swift`. A plain SwiftUI view rendering one
`ReleaseNotes.Entry`: features ABOVE fixes, the version line, the opt-out checkbox, a dismiss
button. It owns no decision logic; the app hands it the entry to show and the binding for the
checkbox.

```swift
#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// The What's New window (ux #13 form A): the default auto-popup and the menu-triggered form.
/// Renders ONE release entry, features first then fixes. Shows no clipboard content -- only
/// bundled release-note strings -- so it needs no screen-capture exclusion (decision 7).
public struct WhatsNewView: View {
    public let version: String
    public let entry: ReleaseNotes.Entry
    /// Bound to AppSettings.showUpdateNotesOnLaunch (the checkbox is the INVERSE: see below).
    @Binding public var suppressAutoPopup: Bool
    public let onDismiss: () -> Void

    public init(version: String, entry: ReleaseNotes.Entry,
                suppressAutoPopup: Binding<Bool>, onDismiss: @escaping () -> Void) {
        self.version = version
        self.entry = entry
        self._suppressAutoPopup = suppressAutoPopup
        self.onDismiss = onDismiss
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text("What's New").font(.title).bold()
                Text(versionLine).font(.callout).foregroundStyle(.secondary)
            }
            if !entry.features.isEmpty {
                section("New features", items: entry.features, icon: "sparkles")
            }
            if !entry.fixes.isEmpty {
                section("Fixes & improvements", items: entry.fixes, icon: "wrench.and.screwdriver")
            }
            Spacer(minLength: 0)
            // The checkbox is opt-OUT: ticking it turns the auto-popup OFF. It binds to the
            // INVERSE of showUpdateNotesOnLaunch (the app passes that binding inverted, or the
            // view inverts here -- keep it in ONE place; see AppDelegate.showWhatsNew()).
            Toggle("Never show update notes again", isOn: $suppressAutoPopup)
                .toggleStyle(.checkbox)
                .font(.callout)
            HStack {
                Spacer()
                Button("Continue") { onDismiss() }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 460, height: 420)   // ux #13 window is ~460 wide
    }

    private var versionLine: String {
        if let date = entry.date { return "Version \(version) · \(date)" }
        return "Version \(version)"
    }

    @ViewBuilder
    private func section(_ title: String, items: [String], icon: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.headline)
            ForEach(items, id: \.self) { item in
                Label(item, systemImage: icon).font(.callout)
            }
        }
    }
}
#endif
```

Note: `suppressAutoPopup` is the inverse of `showUpdateNotesOnLaunch`. Pick ONE place to invert
(recommended: AppDelegate builds the binding as
`Binding(get: { !settings.showUpdateNotesOnLaunch }, set: { update(settings: settings with
showUpdateNotesOnLaunch = !$0) })`), so the view stays a dumb renderer and the Settings checkbox
(Step 6) and this checkbox can't disagree.

### Step 6: `SettingsView.swift` (the General-tab opt-out)

`GeneralTab` gains an "Updates" section (between "Launch at login" and the disabled
placeholder section, or after the auto-paste section -- placement is cosmetic):

```swift
Section("Updates") {
    // Opt-OUT: ticked = don't auto-pop. Binds to the INVERSE of the stored preference, the
    // same inversion the What's New window's checkbox uses, so the two never disagree.
    Toggle("Never show update notes again", isOn: Binding(
        get: { !settings.showUpdateNotesOnLaunch },
        set: { settings.showUpdateNotesOnLaunch = !$0 }
    ))
} footer: {
    Text("Turning this off only stops the pop-up. What's New stays in the menu-bar icon, badged, until you've seen the latest notes.")
        .font(.callout).foregroundStyle(.secondary)
}
```

(The footer text restates the ux #13 promise so the user knows the menu entry persists.)

### Step 7: `MenuBarController.swift` (set the flag, un-hide the entry)

Three small, surgical changes; the icon mapping is already done (ui-08's `MenuBarIconState`).

**(a)** `updateState` gains an `updateAvailable: Bool` parameter and stores it to the existing
stub field, which `resolve(...)` already reads:

```swift
public func updateState(
    itemCount: Int,
    paused: Bool,
    syncStatus: String,
    isLocked: Bool,
    lastClip: HistoryRow?,
    isMaskedForRecording: Bool,
    cloudStatusText: String,
    updateAvailable: Bool          // NEW: the ui-10 flag (was a hard-coded-false stub field)
) {
    // ... existing count/pulse/state assignment ...
    self.updateAvailable = updateAvailable     // resolve() already maps this to the sparkle
    self.popoverModel = MenuBarPopoverModel(
        // ... existing fields ...,
        updateAvailable: updateAvailable        // NEW: drives the popover's What's New row
    )
    // ... existing popover-refresh + applyIcon() ...
}
```

The `private var updateAvailable = false` line (currently commented "ui-10 stub; never set true
in v1") stays as the storage; only its comment changes ("set by ui-10's unseen-notes flag").

**(b)** `MenuBarPopoverModel` gains `updateAvailable: Bool`, and `MenuBarPopoverContent` renders
the What's New row only when it is set (still hidden-not-disabled, now flag-driven):

```swift
// In MenuBarPopoverModel:
var updateAvailable: Bool

// In MenuBarPopoverContent.body, where the ui-08 comment notes What's New is ABSENT:
if model.updateAvailable {
    commandRow("What's New", systemImage: "sparkles", action: .whatsNew)
}
```

**(c)** `MenuBarController.Action` gains `case whatsNew`.

### Step 8: bundling -- `Package.swift` + `project.yml` (the critical part)

The notes JSON must ship in BOTH the SPM bundle (for `swift run` / `swift test`) and the signed
`.app`. Because the loader lives in `CopyNestCore` and reads `Bundle.module`, the resource goes on
the `CopyNestCore` SPM target, and it then travels into the `.app` automatically because
`project.yml` already pulls `CopyNestCore` as a PACKAGE PRODUCT (XcodeGen/SPM produce the
`CopyNestCore_CopyNestCore.bundle` inside the app).

**`Package.swift`** -- add a `resources:` block to the `CopyNestCore` target (it has none today):

```swift
.target(
    name: "CopyNestCore",
    dependencies: [
        .product(name: "GRDB", package: "GRDB.swift"),
        "CJSCPrivate"
    ],
    path: "Sources/CopyNestCore",
    resources: [
        // `.process` is correct for a single JSON read by path-less Bundle.module lookup:
        // SPM copies it into the target's resource bundle (flattened), which is exactly what
        // ReleaseNotesLoader's `bundle.url(forResource:withExtension:)` expects. Use `.copy`
        // only if a directory structure must be preserved verbatim; a flat JSON does not.
        .process("Resources/release-notes.json")
    ]
)
```

**`project.yml`** -- NO `sources` entry for the JSON. The XcodeGen `CopyNest` target's `sources`
lists only `Sources/CopyNestApp`; the notes resource belongs to `CopyNestCore`, which the app gets
via `- package: CopyNest / product: CopyNestCore`. Adding the JSON to the app target's `sources`
would double-bundle it (in the app's own resources AND the package bundle) and break the
`Bundle.module` lookup. Add a one-line comment so a future editor doesn't "helpfully" add it:

```yaml
# NOTE: release-notes.json ships via the CopyNestCore package product's resource bundle
# (Package.swift `resources:` on CopyNestCore + Bundle.module in ReleaseNotesLoader). Do NOT
# add it to this target's `sources` -- that would double-bundle it and break Bundle.module.
```

**The v0.1 bundled `release-notes.json`** (decision 2): seed it with a real first entry drawn from
this session's shipped features (search, OCR, lock/Touch ID/panic, the row menu, the transform
engine, the menu-bar popover, the settings sidebar), keyed to the current `0.1.0`. The KEY MUST
MATCH `CFBundleShortVersionString` exactly (`0.1.0`), or the decision's `hasNotesForCurrent` is
false and nothing ever shows. Example:

```json
{
  "versions": {
    "0.1.0": {
      "date": "June 2026",
      "features": [
        "Search your history by content, including text inside images (OCR, opt-in).",
        "Lock with Touch ID, a panic hotkey (⌃⌥⌘L), and idle auto-lock.",
        "Right-click any row for paste, copy, pin, set TTL, open URL, and more.",
        "Reshape a clip before it pastes with the new transform engine.",
        "A richer menu-bar popover: the last clip, a one-tap paste, and a quick row."
      ],
      "fixes": [
        "Per-category retention (TTL) now actually expires and purges old clips.",
        "History masks while a screen recording is active.",
        "Credential rows re-mask the instant the panel closes."
      ]
    }
  }
}
```

(If the project owner would rather ship a placeholder until a release is cut, a single
`"features": ["First public build of CopyNest."], "fixes": []` entry under `0.1.0` is fine -- the
point is the key matches and the file decodes. Decide at implementation; the loader + decision
don't care about the contents.)

### Step 9: `AppDelegate.swift` (the launch check, the window, the feed)

A small `UpdateNotesController` value pulls the pieces together (loader + store + current
version), kept testable-adjacent but constructed by the app (the pure parts are already covered by
their own tests, so this can be inline state if preferred):

```swift
// New state, built in bootstrap():
private let updateNotesStore = UpdateNotesStore()
private let releaseNotes = ReleaseNotesLoader()          // Bundle.module in production
private var whatsNewWindow: NSWindow?

/// The current marketing version from the bundle ("0.1.0"). A missing key (never in a real
/// build) reads as "0.0.0", which the decision treats as not-an-advance, so nothing pops.
private var currentVersion: String {
    Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
}

/// Whether there are notes the user hasn't seen (drives the menu-bar sparkle + What's New row).
/// Pure-ish: reuses the same decision the launch check ran, but as a standalone query the
/// menu feed can call any time (it does NOT auto-show; it only reports the badge state).
private var hasUnseenUpdateNotes: Bool {
    UpdateNotesDecision.evaluate(
        currentVersion: currentVersion,
        lastSeenVersion: updateNotesStore.lastSeenVersion,
        showUpdateNotesOnLaunch: settings.showUpdateNotesOnLaunch,
        hasNotesForCurrent: releaseNotes.notes.entry(for: currentVersion) != nil
    ).badge
}
```

The launch check, called in the `bootstrap()` tail (after the existing `refreshMenuBarCount()`,
@MainActor, non-blocking -- the loader read is a tiny synchronous file read, cheap):

```swift
/// On launch: decide whether to pop the notes, badge, or silently advance the marker. Runs
/// after the store/menu are up; does not block launch (the notes file is small and bundled).
private func runUpdateNotesCheckAtLaunch() {
    let outcome = UpdateNotesDecision.evaluate(
        currentVersion: currentVersion,
        lastSeenVersion: updateNotesStore.lastSeenVersion,
        showUpdateNotesOnLaunch: settings.showUpdateNotesOnLaunch,
        hasNotesForCurrent: releaseNotes.notes.entry(for: currentVersion) != nil
    )
    if outcome.storeSilently {
        updateNotesStore.lastSeenVersion = currentVersion   // fresh install / no-notes advance
    }
    if outcome.autoShow {
        showWhatsNew()                                       // writes lastSeenVersion on show
    }
    // The badge needs no extra call: the next refreshMenuBarCount() (already chained after this
    // in bootstrap, and run on every capture) reads hasUnseenUpdateNotes. Re-feed once here so
    // the sparkle lights immediately even before the first capture.
    refreshMenuBarCount()
}
```

`showWhatsNew()` builds/retains the window like `openSettings`/`showAbout`, writes the marker ON
SHOW (decision 5), and re-feeds the menu bar so the badge clears at once:

```swift
/// Present the What's New window (the auto-popup and the menu's What's New both call this).
/// Writes lastSeenVersion = current ON SHOW (the user has been given the notes), then re-feeds
/// the menu bar so the sparkle + the What's New row clear immediately. Shows no clipboard
/// content, so no ScreenCapturePolicy exclusion (decision 7). Reuses the openSettings window
/// pattern: build once, retain, flip to .regular while up so an .accessory app's window can
/// become key, back to .accessory on close.
private func showWhatsNew() {
    let version = currentVersion
    guard let entry = releaseNotes.notes.entry(for: version) else { return }  // nothing to show

    // The viewed transition: mark seen on show, then clear the badge.
    updateNotesStore.lastSeenVersion = version
    refreshMenuBarCount()

    NSApp.setActivationPolicy(.regular)
    NSApp.activate(ignoringOtherApps: true)
    if let whatsNewWindow {
        whatsNewWindow.makeKeyAndOrderFront(nil)
        return
    }
    let suppressBinding = Binding(
        get: { [weak self] in !(self?.settings.showUpdateNotesOnLaunch ?? true) },
        set: { [weak self] suppress in
            guard let self else { return }
            var s = self.settings
            s.showUpdateNotesOnLaunch = !suppress
            self.update(settings: s)
        }
    )
    let view = WhatsNewView(version: version, entry: entry, suppressAutoPopup: suppressBinding) {
        [weak self] in self?.whatsNewWindow?.close()
    }
    let window = NSWindow(contentViewController: NSHostingController(rootView: view))
    window.title = "What's New in CopyNest"
    window.styleMask = [.titled, .closable]
    window.isReleasedWhenClosed = false
    window.center()
    self.whatsNewWindow = window
    restoreAccessoryPolicyWhenSettingsCloses(window)   // reuse the existing .accessory restorer
    window.makeKeyAndOrderFront(nil)
}
```

(`restoreAccessoryPolicyWhenSettingsCloses` currently stores ONE observer in
`settingsCloseObserver`; if both the Settings window and the What's New window can be open and
closed independently, give the What's New window its own stored observer to avoid one close
clobbering the other's restore. A second `whatsNewCloseObserver` property mirrors the existing
one. Call this out in review; the existing single-observer shape was sized for one reused window.)

Wire-ups:
- `bootstrap()` tail: call `runUpdateNotesCheckAtLaunch()` after the existing
  `refreshMenuBarCount()` line (it re-feeds, so the order is fine; the launch check is the last
  thing).
- `refreshMenuBarCount()`: add `updateAvailable: self.hasUnseenUpdateNotes` to the `updateState`
  call. (Every existing caller -- launch, capture, popover-open, lock, unlock, pause -- now feeds
  the real badge state for free.)
- `configureMenuBar()`'s action switch: `case .whatsNew: self.showWhatsNew()`.

### Step 10: doc sync

- `docs/ui-design.md` §14 row 13: PLANNED -> **SHIPPED** (window form A; popover B / banner C
  deferred). §5.1 update-badge note: the sparkle is now driven by unseen bundled notes, no longer
  a stub.
- `docs/feature-implementation.md` §10: "Update notes" -> Shipped (window form; B/C deferred, no
  remote changelog). §2 surface inventory + §9 popover note: "What's New hidden until ui-10" flips
  to "shown in the popover when there are unseen notes; opens the What's New window".

## Security / invariants note

This is the lowest-surface feature in the plan set; state it plainly so a reviewer does not hunt
for a threat that isn't there:

- **No network.** The notes are a bundled, read-only JSON file. No fetch, no URL, no
  `network.client`. (A remote changelog would be a separate, opt-in plan.)
- **No clipboard content, ever.** The What's New window renders only static release-note strings
  from the bundle. It is NOT a clipboard-content surface, so -- unlike the panel and the ui-08
  popover -- it correctly needs no `ScreenCapturePolicy` exclusion. Its absence is deliberate, not
  an oversight.
- **No new entitlement, no Keychain, nothing leaves the device, nothing logged.** The only
  persisted state is a version string in UserDefaults (`lastSeenVersion`) and one bool in the
  existing settings (`showUpdateNotesOnLaunch`); neither is secret. No content or version data is
  logged.
- **The only correctness risks are the version compare and the fresh-install policy.** A wrong
  compare would pop the notes on the wrong launch (or never); a fresh install must NOT be greeted
  with a changelog. Both are pinned by the unit matrix below. The loader degrades a
  missing/corrupt notes file to "no notes" -- a broken file can never crash launch or pop an
  error.
- **`lastSeenVersion` is app-version bookkeeping, isolated from `AppSettings`** (so it never
  rides the iCloud settings sync feature-12 will add, and never pollutes the settings round-trip
  tests).

## Non-goals

- **No remote / fetched changelog.** Bundled notes only; the network path is explicitly out of
  scope (and would need its own opt-in + entitlement justification).
- **The popover form (B) is DEFERRED.** ux #13 shows a compact in-popover card; v1 ships only the
  window (A), reused as both the auto-popup and the menu-triggered surface. The What's New menu
  entry opens the WINDOW, not a distinct popover card.
- **The panel banner form (C) is DEFERRED.** The slim in-panel "Updated to N" bar is a third
  rendering of the same data; not built in v1.
- **No "Check for Updates" / Sparkle-style updater.** This feature only tells the user what
  changed in the version they are already running; it does not check for, download, or install
  updates. (The ux #14 About window lists a "Check for Updates" button -- that is ui-11's / a
  future plan's concern, not this one.)
- **No per-version "history" list.** The window shows the CURRENT version's entry only. A
  scrollable all-versions changelog is not in scope (the JSON holds prior entries for the record,
  but v1 renders only `entry(for: currentVersion)`).
- **No markdown rendering.** Notes are plain strings in arrays, rendered as labeled bullets. Rich
  markdown in the notes is not parsed.

## Test plan

XCTest, all pure/injectable -- no AppKit, no `Bundle.module` mocking gymnastics (the loader takes
`init(data:)`), no sleeps. The version-compare decision and the loader are the whole testable
surface; the window, the icon flip, and the menu entry are the impure edges, review/live verified.

### `UpdateNotesDecisionTests.swift` (new, Core, ~16 cases)

The decision matrix (the core of the feature):

| # | Test | Locks in |
|---|---|---|
| 1 | `testFreshInstallDoesNotPopButStoresSilently` | `lastSeen == nil` -> `autoShow=false, badge=false, storeSilently=true` (no changelog for a first-run user; advance the marker) |
| 2 | `testAdvanceWithNotesAndFlagOnAutoShowsAndBadges` | `0.1.0` over `0.0.9`, flag on, hasNotes -> `autoShow=true, badge=true, storeSilently=false` |
| 3 | `testAdvanceWithFlagOffBadgesButDoesNotAutoShow` | same advance, flag OFF -> `autoShow=false, badge=true` (opt-out suppresses ONLY the pop-up; the badge persists) |
| 4 | `testEqualVersionDoesNothing` | `0.1.0` == `0.1.0` -> all false (already seen) |
| 5 | `testDowngradeDoesNotPopAndDoesNotRewriteMarker` | `0.1.0` lastSeen, current `0.0.9` -> all false incl. `storeSilently=false` (keep the high-water mark) |
| 6 | `testAdvanceWithNoNotesStoresSilentlyNoBadge` | advance but `hasNotesForCurrent=false` -> `storeSilently=true`, no badge, no show (never an empty What's New) |
| 7 | `testFreshInstallIgnoresFlag` | `lastSeen == nil` with flag on -> still no auto-show (fresh-install rule beats the flag) |

`Version.compare` edge cases (the off-by-one-prone seam):

| # | Test | Locks in |
|---|---|---|
| 8 | `testCompareEqual` | `"1.0.0"` == `"1.0.0"` -> `.orderedSame` |
| 9 | `testCompareTwoVsThreeComponentsZeroPads` | `"1.0"` == `"1.0.0"` -> `.orderedSame` (shorter zero-pads) |
| 10 | `testComparePatchAdvance` | `"1.0.0"` < `"1.0.1"` |
| 11 | `testCompareMinorBeatsPatch` | `"1.0.9"` < `"1.2"` (`1.2` == `1.2.0`) |
| 12 | `testCompareMajor` | `"2.0.0"` > `"1.9.9"` |
| 13 | `testCompareDoubleDigitComponents` | `"1.10.0"` > `"1.9.0"` (numeric, not lexical -- the classic trap) |
| 14 | `testCompareNonNumericComponentDegradesToZero` | `"1.0.x"` == `"1.0.0"` (a stray non-numeric reads as 0, safe) |
| 15 | `testCompareEmptyOrZeroFallback` | `"0.0.0"` (the missing-bundle-key fallback) is not an advance over any real version |
| 16 | `testCompareLeadingZeros` | `"1.01"` == `"1.1"` (Int parse drops leading zeros) |

### `ReleaseNotesTests.swift` (new, Core, ~6 cases)

Loader with INJECTED data (and one real-bundle smoke test):

| # | Test | Locks in |
|---|---|---|
| 1 | `testLoadsValidNotesFromData` | a well-formed JSON decodes; `entry(for: "0.1.0")` returns the entry with its features + fixes |
| 2 | `testFeaturesAndFixesPreserveOrder` | the arrays come back in author order (features render above fixes is the VIEW's job; the model just preserves the lists) |
| 3 | `testMissingVersionReturnsNil` | `entry(for:)` for a version not in the file -> nil (drives `hasNotesForCurrent=false`) |
| 4 | `testMalformedJSONDegradesToEmpty` | garbage bytes -> empty `versions`, NO throw (a broken file can't crash launch) |
| 5 | `testEmptyDataDegradesToEmpty` | zero bytes -> empty notes, no throw |
| 6 | `testRealBundledNotesLoadAndContainCurrentVersionKey` | `ReleaseNotesLoader(bundle: .module)` loads the shipped file and has an entry whose key matches the test's expected version -- the canary that the JSON is actually bundled AND keyed correctly (catches a `.process` mis-wire or a version-key typo) |

### `UpdateNotesStoreTests.swift` (new, Core, ~3 cases)

On an injected `UserDefaults(suiteName:)` (the `SettingsStoreTests` pattern):

| # | Test | Locks in |
|---|---|---|
| 1 | `testFreshStoreReturnsNil` | a clean suite -> `lastSeenVersion == nil` (the fresh-install signal) |
| 2 | `testSetThenReadRoundTrips` | set `"0.1.0"`, read back `"0.1.0"` |
| 3 | `testSetNilClears` | set then set nil -> reads nil again |

Suite count: 405 -> **≈430** (16 + 6 + 3 = 25 new). The exact figure may shift a case or two; green
is the bar. Expected ripple: none in the existing suite. `AppSettings` grows one field, covered by
the existing back-compat decode test (an old blob without the key decodes to `true`); add one
explicit round-trip if the suite tests fields individually. `MenuBarController.updateState` grows
one parameter (`updateAvailable`), but it is never constructed under `swift test` (a real
`NSStatusItem`) and its only callers are `AppDelegate` methods updated here, so nothing breaks.

### Verified by review / live pass, not unit test

- **The What's New window renders** (features above fixes, the version line, the checkbox, the
  Continue button): the entry-to-view mapping is trivial SwiftUI; review confirms features render
  before fixes and the checkbox binds to the inverse of `showUpdateNotesOnLaunch`. The user live
  pass eyeballs the window (hand it over, decision below).
- **The launch auto-show fires on a real version advance**: review traces
  `runUpdateNotesCheckAtLaunch` -> `evaluate` -> `showWhatsNew`; the decision matrix proves the
  branch logic headless. A live check on a real upgrade (or by hand-seeding an older
  `lastSeenVersion`) confirms the window pops once.
- **The viewed transition clears the badge**: review confirms `showWhatsNew` writes
  `lastSeenVersion = current` before `refreshMenuBarCount`; live confirms the sparkle + the
  What's New menu entry disappear after viewing.
- **ui-08 activation**: review confirms `updateState(updateAvailable:)` feeds the existing
  `resolve` (sparkle lights) and the popover row shows; live confirms the indigo sparkle badge and
  the What's New entry appear when notes are unseen and clear after viewing.
- **Bundling in both build systems**: `testRealBundledNotesLoadAndContainCurrentVersionKey` proves
  the SPM/`swift test` path; an `.app` build (`make app` / xcodebuild) + opening What's New
  confirms the resource is in the signed bundle (the package-product bundle path).

## UI-verification note

This loop runs **no live automation** (the standing preference: for UI plans, ask before running
the `copynest-ui-automation` live pass; the user often verifies the UI themselves). Hand the
visual What's New window to the user. The headless surfaces (the decision matrix, the version
compare, the loader, the store) are fully unit-covered above; the visual/impure edges below need
the live app.

**User live checklist:**

1. First-ever launch (or after clearing `ai.copynest.lastSeenVersion.v1`): NO What's New window
   pops; the menu-bar icon has no sparkle. (The marker is silently set to the current version.)
2. Simulate an upgrade: set `ai.copynest.lastSeenVersion.v1` to an older string (e.g. `0.0.9`) in
   the app's defaults domain, relaunch -> the What's New window pops once, showing the current
   version's New features ABOVE Fixes; the menu-bar icon shows the indigo sparkle and the popover
   gains a "What's New" entry.
3. Close the window (Continue or ⌘W) -> the sparkle and the What's New menu entry clear; relaunch
   -> nothing pops again (the marker is now current).
4. With the badge present, tick "Never show update notes again" (in the window or General
   settings) and re-seed an older `lastSeenVersion` -> on relaunch the window does NOT auto-pop,
   but the sparkle + What's New entry are still there; clicking What's New opens the window.
5. Equal version (normal relaunch, marker already current): nothing pops, no sparkle.

## Done-criteria checklist

Restated from `ui-10-update-notes.md` "Done when":

- [ ] **A version bump shows the notes once.** *Verify:* `UpdateNotesDecisionTests` 2 + 7 (advance
      auto-shows; fresh install does not) + `Version.compare` 8-16; the viewed transition writing
      the marker on show (review) so it shows ONCE; live checks 2-3.
- [ ] **Opting out keeps the menu item and the badge.** *Verify:* `UpdateNotesDecisionTests` 3
      (flag off -> badge true, auto-show false) + the popover row driven by `model.updateAvailable`
      (review) + the General-tab opt-out binding; live check 4.
- [ ] **Fresh install is not greeted with a changelog.** *Verify:* `UpdateNotesDecisionTests` 1 + 7
      (nil lastSeen -> no pop, silent store) + live check 1.
- [ ] **Notes ship in the app bundle (window form), features above fixes.** *Verify:*
      `ReleaseNotesTests` (incl. the real-bundle canary 6) + the `WhatsNewView` features-then-fixes
      order (review); the `Package.swift` `.process` resource + the `project.yml` no-`sources`
      note; an `.app` build canary (live).
- [ ] **ui-08 sparkle + What's New entry activate on unseen notes and clear on view.** *Verify:*
      `updateState(updateAvailable:)` feeding `resolve` + the popover row (review); live checks 2-3.
- [ ] **`swift build` and `swift test` green (≈430), zero warnings.**

## Risks / open questions

1. **The downgrade / high-water-mark choice.** On a rollback (`current < lastSeen`) the decision
   does NOT pop and does NOT rewrite the marker downward (`storeSilently: false`), so a later
   re-upgrade to the version they already saw correctly shows nothing. The alternative (rewrite the
   marker down so the re-upgrade re-pops) was rejected as the wrong mental model ("you already saw
   0.3's notes"). Documented; revisit only if a real downgrade-then-different-build flow appears.
2. **The current-version key must match `CFBundleShortVersionString` exactly.** If the bundled
   JSON keys `"0.1"` but the Info.plist says `"0.1.0"`, `hasNotesForCurrent` is false and nothing
   ever shows. The real-bundle canary test (`ReleaseNotesTests` 6) guards this; keep the JSON key
   in sync with `Info.plist` on every release (a release-checklist item, noted here).
3. **Two app windows sharing the single `.accessory`-restore observer.** `showWhatsNew` reuses
   `restoreAccessoryPolicyWhenSettingsCloses`, which stores ONE observer in `settingsCloseObserver`.
   If the user has Settings AND What's New open and closes one, the other's restore observer is
   overwritten, so closing the second may not drop back to `.accessory` (a lingering Dock icon).
   Mitigation: give What's New its own `whatsNewCloseObserver` property (a 3-line change). Flag in
   review; the feature-05 cleanup already proved the single-observer-per-window shape.
4. **`Bundle.module` under `swift run` (unbundled).** The SPM resource bundle is produced for
   `swift run` and `swift test` alike, so `make run`'s unbundled smoke build finds the notes. The
   signed `.app` gets them via the package product. The one path that would NOT have them is a
   hand-rolled build that links `CopyNestCore` sources without its resource bundle -- not a path
   this repo uses. Noted for completeness.
5. **The launch check timing.** `runUpdateNotesCheckAtLaunch` runs at the end of `bootstrap()`,
   @MainActor, after the store/menu are up. The loader read is a small synchronous file read
   (cheap); it does not block any async work. If the auto-popup feels intrusive on launch, gating
   it behind a short delay or the first idle is a one-line change, but v1 pops immediately (the ux
   #13 model is "after an update").
6. **The opt-out checkbox inversion.** `showUpdateNotesOnLaunch` (true = show) vs the checkbox
   label "Never show update notes again" (ticked = don't show) is an inversion that must live in
   exactly ONE place per surface. Both the window's checkbox and the General-tab toggle invert via
   the same `Binding(get: { !flag }, set: { flag = !$0 })` shape; review confirms they can't
   disagree (they write the same underlying `settings.showUpdateNotesOnLaunch`).

---
*Generated: 2026-06-13*
*Based: docs/plan/ui-10-update-notes.md, docs/plan/PROGRESS.md (ui-08 updateAvailable-modeled-never-set + the hidden What's New + updateState feed + the ScreenCapturePolicy/pure-seam discipline; ui-01/infra-01/feature-02 the AppSettings field-addition pattern + SettingsStore; ui-09 the NavigationSplitView Settings + GeneralTab; the ui-07 hidden-not-disabled rule), docs/feature-implementation.md §10 + §2 + §9, docs/ui-design.md §14 + §5.1, docs/ui/ux-design.html #13 (the three forms: window A default, popover B, panel banner C; New features above Fixes; the Never-show checkbox suppresses only the auto-popup; the badged icon + menu item persist until viewed), CLAUDE.md §5/§6/§7, source at HEAD 9a216e3: Sources/CopyNestUI/MenuBar/MenuBarController.swift (the updateAvailable stub field + MenuBarPopoverModel + the hidden What's New + updateState + Action), Sources/CopyNestUI/MenuBar/MenuBarIconState.swift (the .updateAvailable case + sparkle mapping, already shipped by ui-08), Sources/CopyNestApp/AppDelegate.swift (bootstrap tail + refreshMenuBarCount + showAbout/openSettings window pattern + restoreAccessoryPolicyWhenSettingsCloses + configureMenuBar action switch), Sources/CopyNestCore/Models/Settings.swift (the field-addition pattern) + Sources/CopyNestCore/Storage/SettingsStore.swift (the UserDefaults persistence pattern), Sources/CopyNestUI/Settings/SettingsView.swift (GeneralTab post-ui-09), Sources/CopyNestUI/Onboarding/OnboardingView.swift (a bundled SwiftUI view; the window presentation mirrors openSettings, as Onboarding is not yet wired), Sources/CopyNestApp/CopyNestApp.swift (SettingsRoot), Sources/CopyNestApp/Resources/Info.plist (CFBundleShortVersionString 0.1.0), Package.swift (CopyNestCore has no resources block today; CopyNestApp uses .process for Assets) + project.yml (CopyNestCore pulled as a package product, sources lists only CopyNestApp); format model: docs/plan/ui-08-menubar-icon-popover-detailed.md and docs/plan/feature-05-lock-touchid-panic-detailed.md*
*Prompt: Expand the ui-10 light plan into an implementation-ready plan for a low-security-surface feature: a pure UpdateNotesDecision (Version.compare numeric dotted compare; fresh-install no-pop + silent-store, advance-with-notes-and-flag pops once, flag-off badges-but-no-pop, equal/downgrade nothing) as the unit-tested core; a ReleaseNotes Codable (version -> {features, fixes}) with an injectable ReleaseNotesLoader (init(data:) for tests, Bundle.module for production, malformed-degrades-to-empty); a tiny UpdateNotesStore holding lastSeenVersion OUTSIDE AppSettings; AppSettings.showUpdateNotesOnLaunch (default true) with a General-tab Never-show opt-out; the WhatsNewView window (form A, features above fixes) as both the auto-popup and the menu-triggered surface, with popover B and banner C deferred; the viewed transition writing lastSeenVersion on show; ui-08 activation via updateState(updateAvailable:) feeding the existing resolve + un-hiding the popover What's New row; resource bundling in BOTH Package.swift (.process on CopyNestCore) and project.yml (no sources change, rides the package product); and a ~25-case test plan growing the suite from 405 to ≈430.*
