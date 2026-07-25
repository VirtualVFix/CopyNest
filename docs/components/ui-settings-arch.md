# Settings shell and the Permissions pane
#copynest/ui-settings #arch

**Related**:

> [[logging-arch]]: the Settings ▸ Logs view (ui-19) that shares this sidebar shell; the activity log the Permissions pane writes its two metadata-only lines into
> [[notifications-arch]]: ui-12's NoticeCenter, the source of the permission notice that ui-15 will deep-link onto this pane
> [[design]]: §6 security architecture and §7.5 the entitlement status table this pane surfaces read-only
> [[ui-design]]: §8 the Settings window spec (the per-section inventory and the Permissions grouping)
> [[permission-deferral-arch]]: the ui-15 defer gate `PasteboardAccess` feeds, and fix-12's `.default` to `systemDefault` remap
> [[settings-arch]]: the fix-17 per-field decode resilience behind every field this window reads/writes, and the `settingsReset` advisory a corrupt saved blob can surface
> [[screen-capture-exclusion-arch]]: the `ScreenCaptureExclusion` choke point behind the always-on "screen-capture exclusion" row this pane surfaces read-only

The Settings window is a `NavigationSplitView` sidebar (ui-09): a `SettingsSection` enum drives a
left list, and the selected section renders its `Form` in the detail pane. This doc covers the
shell (the section enum and the persisted-selection deep-link seam), the **Permissions pane**
(ui-13, the read-only home for every grant CopyNest depends on), and the **capture-animation
category checklist** (ui-14, the General-tab per-category pulse toggles plus the pure predicate and
the capture-hook seam that drive the menu-bar icon pulse). The Logs section that rides the same
shell is documented in [[logging-arch]].

The Permissions pane is honest by construction. It groups grants by **who actually controls
them**: CopyNest can flip its own capabilities, but the OS owns the TCC grants, so the pane
reflects those and deep-links to System Settings rather than pretending it can grant them in
process. Every row carries metadata only (a fixed label, a status pip, and a deep-link URL or a
count), never clipboard content, so the window keeps its default `sharingType` (no screen-capture
exclusion needed).

## Links
- [NSPasteboard.accessBehavior](https://developer.apple.com/documentation/appkit/nspasteboard/accessbehavior)
- [AXIsProcessTrusted (Accessibility)](https://developer.apple.com/documentation/applicationservices/1462089-axisprocesstrusted)
- [System Settings deep-link scheme (x-apple.systempreferences)](https://developer.apple.com/documentation/devicemanagement)

**Internal**:

- Sources/CopyNestUI/Settings/SettingsView.swift (the `SettingsSection` enum + `selectionDefaultsKey`; the General-tab checklist + `categoryToggleBinding`)
- Sources/CopyNestUI/Settings/CaptureAnimationCategoryList.swift (the shared category labels + `controlsEnabled`)
- Sources/CopyNestUI/Settings/PermissionsViewModel.swift (the headless view model + pure row builders)
- Sources/CopyNestUI/Settings/PermissionsTab.swift (the dumb view + `StatusPip`)
- Sources/CopyNestCore/Models/Settings.swift (`captureAnimationCategories` + the pure `shouldAnimateCapture(for:)`)
- Sources/CopyNestCore/Capture/CaptureCoordinator.swift (the `onCapture` seam carrying the escalated committed `PrimaryType`)
- Sources/CopyNestApp/AppDelegate.swift (`makePermissionsViewModel`, `watchedFolderHealth`, `openSettings(to:)`, `handleCaptureCommitted(category:)`)
- Sources/CopyNestApp/CopyNestApp.swift (`SettingsRoot` injects the factory)
- Sources/CopyNestCore/Capture/PasteboardAccess.swift (`PasteboardAccess`, the 15.4-gated clipboard state)
- Sources/CopyNestCore/Security/AccessibilityPermission.swift (`isGranted` / `prompt()`)
- Tests/CopyNestUITests/PermissionsViewModelTests.swift
- Tests/CopyNestUITests/SettingsSectionTests.swift
- Tests/CopyNestUITests/MenuBarIconStateTests.swift (the capturing-visual-is-fixed guard)
- Tests/CopyNestCoreTests/{SettingsStoreTests,AppSettingsChangeMessagesTests,CaptureCoordinatorTests}.swift
- docs/plan/ui-13-permissions-settings-detailed.md
- docs/plan/ui-14-capture-animation-by-category-detailed.md

## Purpose

A security app should let the user see, in one place, exactly what it can touch and who granted
it. Before ui-13 the Accessibility status lived inside the General tab and the rest of the grants
were implicit. The Permissions pane pulls them together: the app-managed capabilities the user can
flip here, the OS-managed grants the app can only reflect and deep-link, the always-on guarantees
that have no toggle, and the entitlements that are declared but inactive until sync ships.

The split is the load-bearing honesty. CopyNest cannot grant a TCC permission in process (the OS
owns Accessibility and the macOS 15.4+ pasteboard-access choice), so the pane never shows a fake
"Allow" button for those. It shows the live status and opens the right System Settings page.

## Type inventory

The shell enum lives in `SettingsView.swift`; everything else is in the two ui-13 files under
`Sources/CopyNestUI/Settings/`. The view model is `@MainActor` and headless (no view), so the whole
row surface unit-tests with injected fakes.

| Type | File | Role |
|---|---|---|
| `SettingsSection` | `SettingsView.swift` | The sidebar enum (now `public`). ui-13 inserts `.permissions` at index 6, between `.keyboard` and `.logs`; `.logs` stays last and the first six keep their raw values, so a persisted selection can't shift. `title` / `systemImage` per case (`checkmark.shield` for permissions). |
| `SettingsSection.selectionDefaultsKey` | `SettingsView.swift` | One `public` constant, `"settings.selectedSection"`, so the `@AppStorage` selection and the app-module deep-link helper write the SAME string. |
| `PermissionGroup` | `PermissionsViewModel.swift` | The four groups, `.appManaged` / `.systemManaged` / `.alwaysOn` / `.notInUse`, each with a section title. The order is fixed (app-managed first, not-in-use last). |
| `PermissionRowID` | `PermissionsViewModel.swift` | Stable id per row (`launchAtLogin`, `autoPaste`, `captureImages`, `watchFolders`, `touchIDReveal`, `ignoredApps`, `accessibility`, `clipboard`, `sandbox`, `encryption`, `screenCaptureProtection`, `recordingMask`, `iCloudSync`). |
| `PermissionStatus` | `PermissionsViewModel.swift` | The status pip state: `.on` / `.off` / `.attention` / `.ask` / `.unavailable` / `.info`. `.unavailable` is the honest pre-15.4 clipboard state, never rendered as denied. |
| `PermissionControl` | `PermissionsViewModel.swift` | What the row renders on its right: `.toggle`, `.systemSettings`, `.requestAndSystemSettings`, `.folderHealth(summary)`, `.ignoreCount(n)`, `.readOnly`. |
| `PermissionRow` / `PermissionGroupSection` | `PermissionsViewModel.swift` | The pure row data (id, group, title, detail, status, control, SF Symbol, deep-link URL, log name) and the grouped section. Both `Equatable` + `Sendable`. |
| `WatchedFolderHealth` / `FolderAccessSummary` | `PermissionsViewModel.swift` | Folder-health metadata: one display name + a bool per folder, reduced to `total` / `needingAccess` counts. Counts only reach a row, never names. |
| `PermissionsViewModel` | `PermissionsViewModel.swift` | The headless seam: holds the live probe values as `@Published`, recomputes the four sections, owns the deep-link URLs + the one-time Accessibility request, and emits two metadata-only `AppLog` lines. Mirrors `LogsViewModel`. |
| `PermissionsTab` / `StatusPip` | `PermissionsTab.swift` | The dumb view: a `Form` of grouped sections, a `rowView` switch over `PermissionControl`, and a small `StatusPip` that maps a `PermissionStatus` to an SF Symbol + tint. |

## The flow: probes to rows to controls

```mermaid
flowchart TD
    subgraph Probes["AppDelegate probes (read-only)"]
        direction TB
        P1["accessibilityGranted · AccessibilityPermission.isGranted"]
        P2["clipboardAccess · NSPasteboard.accessBehavior (15.4+)"]
        P3["loginItemEnabled · loginItems.isEnabled"]
        P4["folderStatuses · watchedFolderHealth()"]
        P5["settingsSnapshot · AppSettings"]
        P1 ~~~ P2 ~~~ P3 ~~~ P4 ~~~ P5
    end

    Probes --> VM["PermissionsViewModel.refresh()"]
    VM --> Pub["@Published accessibility / clipboard / loginItemOn / folderSummary"]
    Pub --> Build["buildSections(...) · four pure builders"]
    Build --> Sections["[PermissionGroupSection] of [PermissionRow]"]
    Sections --> Tab["PermissionsTab · rowView switch on control"]

    Tab -->|".toggle"| Bind["$settings.field binding (U1 update path)"]
    Tab -->|".systemSettings / .requestAndSystemSettings"| Link["VM.openSystemSettings / requestAccessibility"]
    Tab -->|".folderHealth / .ignoreCount"| Jump["selectedSection = .capture"]
    Tab -->|".readOnly"| Label["status pip + label only"]
```

`refresh()` runs on `onAppear` and again on `NSApplication.didBecomeActiveNotification` (the app
regains focus exactly when the user returns from System Settings, so the status re-reads then).
`sections` is a pure function of the published values plus the settings snapshot, which is why the
whole row surface is unit-testable with no window and no live OS.

## The four permission groups

The pane is honest about control. Each group answers "who grants this", and the controls follow
from the answer.

| Group (section title) | Rows | Who controls the grant | What the pane offers |
|---|---|---|---|
| Managed by CopyNest (`appManaged`) | Launch at login, Auto-paste, Capture clipboard images, Watch folders, Require Touch ID to reveal, Ignored apps | CopyNest (flips a settings field or the login item) | Real toggles bound to the existing `$settings.<field>`; folder-health and ignore-count rows jump to Capture |
| Managed by macOS (`systemManaged`) | Accessibility, Clipboard access | The OS (TCC grant / macOS 15.4+ pasteboard privacy) | Live status pip + "Open System Settings…" deep-link; Accessibility also offers a one-time "Request…" |
| Always on (`alwaysOn`) | Runs sandboxed, History encrypted, Windows hidden from capture, Masks while recording | Built-in, no grant exists | Read-only transparency rows (info pip, no control) |
| Not in use yet (`notInUse`) | iCloud sync (CloudKit) | Inactive until feature-12 ships | Read-only, off until end-to-end-encrypted sync lands |

**App-managed rows reflect the live state, not an optimistic flag.** `launchAtLogin` deliberately
reads the OS login-item state (`loginItemEnabled`), not `settings.launchAtLogin`, so the row can't
claim a registration the OS doesn't have. The toggle bindings route through the existing U1
`AppDelegate.update(settings:)` path, so a flip is logged by the `changeMessages` observer and the
login item reconciles, with no new persisted field and no second log line from the pane.

**System-managed rows never fake a grant.** Accessibility maps to `.on` (granted) or `.attention`
(needed for auto-paste); its control is `.requestAndSystemSettings`, so the user can fire the
one-time `AccessibilityPermission.prompt()` or jump to the Privacy ▸ Accessibility page. The
clipboard row maps `PasteboardAccess` to a pip and deep-links to the Privacy root.

| `PasteboardAccess` | Status pip | Row detail |
|---|---|---|
| `.allow` | `.on` | "CopyNest may read the clipboard." |
| `.ask` | `.ask` | "macOS asks before each read." |
| `.deny` | `.attention` | "Reading the clipboard is turned off in System Settings." |
| `.systemDefault` | `.ask` | "No choice yet. macOS may ask when CopyNest first reads the clipboard." |
| `.unknown` | `.unavailable` | "Managed by macOS 15.4+." |

The `.unknown` case is the pre-15.4 (or unavailable) state. It reads "Managed by macOS 15.4+" and
maps to `.unavailable`, NEVER to denied: the user hasn't turned anything off, the OS just can't
report it on that version. `.systemDefault` (fix-12) is a fresh 15.4+ install that has never
triggered the OS alert; it renders the same pip as the genuine `.ask` state (both read as "not
decided yet" to the user) but carries its own detail line, since capture is already proceeding
under `.systemDefault` while a true `.ask` is still deferring. The 15.4 gate is confined to
`systemClipboardAccess()`, so the view model body never touches an AppKit version check.

**Always-on rows have no toggle on purpose.** A toggle on the sandbox, the Secure Enclave key
wrap, the screen-capture exclusion, or the recording mask could only weaken a guarantee this pane
exists to confirm, so those rows are read-only transparency.

## The deep-link seam (ui-15)

`SettingsSection.selectionDefaultsKey` is exposed as one `public` constant so two writers agree on
the string: the `@AppStorage(...)` that backs the sidebar selection, and
`AppDelegate.openSettings(to: SettingsSection)`, which writes the key BEFORE building and showing
the window so the target section is selected when the view first appears. ui-15 reuses this as
`openSettings(to: .permissions)` to land a permission notice (ui-12) directly on the pane. Inside
the pane, the folder-health and ignore-count rows reuse the same mechanism locally, setting
`selectedSection = .capture` to send the user to the folder list / deny-list editor that owns the
underlying data.

## Logging: two metadata-only lines

The pane writes through the same injected `AppLog` shim every other app action uses (see
[[logging-arch]]), category `permissions`, level `.info`:

- **Deep-link opened**: `Opened System Settings: <row log name>` (for example "Accessibility"),
  emitted by `openSystemSettings(for:)`. The `logName` is a fixed per-row string, never a URL with
  query parameters and never content.
- **Detected grant/revoke**: on `refresh()`, a value that DIFFERS from the prior read logs once
  ("Accessibility permission granted" / "…revoked", or "Clipboard access set to never allow" and
  the like). The FIRST read seeds the baseline and logs nothing, so opening the pane never lies
  about a transition that didn't happen, and a real change logs exactly once.

The app-managed toggles are not logged by the view model; their writes flow through
`update(settings:)` and are recorded by the existing `changeMessages` observer, so a setting change
is logged in exactly one place.

## Security invariants

- **Metadata only, by construction.** A row is a fixed label, a one-line "why", a status pip, and
  a deep-link URL or a count. No row reads a payload, a preview, or a clipboard value. The window
  keeps its default `sharingType` because there is nothing on it to exclude from a screenshot.
- **Counts, not names.** The folder-health row shows `total` / `needingAccess`; the ignored-apps
  row shows a count. A watched-folder display name and a denied bundle id never reach a label. A
  unit test seeds sentinel strings into both inputs and asserts no row leaks them.
- **OS truth, never optimism.** `launchAtLogin` reads the live login-item state; Accessibility and
  clipboard read the live probe each `refresh()`. The pane never caches a "granted" it can't see.
- **`unknown` is not `denied`.** The pre-15.4 clipboard state is rendered as managed-by-OS, so a
  wrong "denied" never misleads the user about their own clipboard.
- **No new attack surface.** The pane adds no persisted setting (`AppSettings` still decodes from
  an empty blob), grants nothing in process, and writes only the two content-free log lines above.
- **No weakening toggle.** The always-on guarantees are read-only; the pane offers no control that
  could flip the sandbox, the encryption, the capture exclusion, or the recording mask off.

## Public surface and wiring

`AppDelegate.makePermissionsViewModel()` builds the view model over the app's real probes
(`AccessibilityPermission.isGranted`, the login-item controller, `watchedFolderHealth()`, the live
`settings`, and the shared `AppLog`); the clipboard read and the Accessibility prompt use the view
model's 15.4-gated defaults. It returns nil before bootstrap (same shape as `makeLogsViewModel`);
`SettingsView` shows a `ContentUnavailableView` placeholder in that case (Settings only opens after
bootstrap, so in practice it is non-nil). `SettingsRoot` injects the factory into `SettingsView`
alongside `makeLogsViewModel`. `watchedFolderHealth()` maps each watched folder to a usable/not
bool using the same `FolderAccess.isAccessible(bookmark:)` capability test the watcher uses (so
they can't disagree), treating a seeded default with no bookmark as accessible.

## Tests

`PermissionsViewModelTests` pins the headless contract with injected fakes and no live OS: the four
grouped row sets and their order, the Accessibility and clipboard status maps (including
`.unknown` → `.unavailable` rendered as managed-by-OS, never denied), the login-item row reading OS
state rather than the stored flag, the folder-health summary, the two deep-link targets, `refresh`
recomputing statuses, the baseline-first logging rule (the first read logs no change; a detected
grant/revoke and a clipboard change each log exactly once, metadata only), the deep-link open
logging once, the Request-then-refresh path, the ignored-apps count, and the security guard that no
row leaks a settings-derived string and the pane adds no required settings key.
`SettingsSectionTests` pins the enum-stability guard: the spec order with `.permissions` at index 6
and `.logs` still last, the title and SF Symbol, the `rawValue` round-trip, the first six raw
values unchanged, and `selectionDefaultsKey` matching the `@AppStorage` string. The `PermissionsTab`
render, the live System Settings deep-link, the real Accessibility prompt, and a live grant are
verified by hand in the running app.

## Capture-animation category checklist (ui-14)

The menu-bar icon plays a brief pulse on every committed copy (ui-08). ui-14 lets the user choose
WHICH categories pulse, under the existing master "Animate menu-bar icon on copy" toggle, without
changing how the pulse looks. The whole feature is one persisted field, one pure predicate, a
settings-UI checklist, and the existing capture hook widened to carry the committed category.

### The field and the predicate

`AppSettings.captureAnimationCategories: Set<PrimaryType>` (in `Models/Settings.swift`) records
which categories animate. It defaults to every `PrimaryType`, so the master toggle alone behaves
exactly as it did before ui-14. The decode is additive: a pre-feature settings blob has no key, so
it loads the all-on default and an upgrade keeps pulsing for everything (the same back-compat shape
`syncedCategories` and `categoryTTLs` use). A `Set`, not nine `Bool`s, mirrors `syncedCategories`.

`AppSettings.shouldAnimateCapture(for:)` is the gate:

```swift
func shouldAnimateCapture(for category: PrimaryType) -> Bool {
    captureAnimationEnabled && captureAnimationCategories.contains(category)
}
```

The master `&&` is first, so a muted master silences every category regardless of the set: one off
switch. The predicate is pure (no status item, no view), so the pulse decision is unit-tested in
Core.

### The checklist UI

The General tab renders a "Pulse for these categories" section: one `Toggle` per `PrimaryType`,
each bound through `categoryToggleBinding($settings, \.captureAnimationCategories, type)`, a small
helper that maps set membership to a `Binding<Bool>` (insert on, remove off). The same helper now
backs the Sync tab's "Categories to sync" list, so the insert/remove boilerplate is written once.

`CaptureAnimationCategoryList` (in `Settings/CaptureAnimationCategoryList.swift`) holds the shared
display labels (`settingsLabel(for:)`) and the enabled-state rule
(`controlsEnabled(_:)` = master on). The label helper is also adopted by the Security-tab TTL list,
so the category names ("Text", "Links", "Credentials", "Personal Info", …) live in one place rather
than three. The whole checklist greys out (`.disabled`) when the master is off, but the checked
state still reads set membership directly, so a greyed list keeps showing the user's choices. The
panel's own `CategoryFilter` keeps its separate wording ("Secrets", "Personal") on purpose.

### The capture-hook seam and the gate

The pulse decision happens in the app module, not the settings UI. `CaptureCoordinator`'s
`onCapture` hook (`CaptureHandler = @Sendable (PrimaryType) -> Void`) fires on every committed copy
(fresh insert or dedup-bump, from every path) and now carries the committed category.
`AppDelegate.handleCaptureCommitted(category:)` runs `shouldAnimateCapture(for:)` and calls
`menuBar?.pulseCapture()` only when it returns true.

```mermaid
flowchart TD
    Cap["CaptureCoordinator commit (insert or dedup-bump)"]
    Esc["committedType = escalate(labels, primary)<br/>credential → personalInfo → raw type"]
    Hook["onCapture(committedType) · PrimaryType only, no content"]
    Gate["AppDelegate.handleCaptureCommitted(category:)"]
    Pred["AppSettings.shouldAnimateCapture(for:)<br/>master on AND category checked"]
    Pulse["MenuBarController.pulseCapture() · no argument"]
    Icon["MenuBarIconState.capturing · one fixed glyph + green dot"]

    Cap --> Esc --> Hook --> Gate --> Pred -->|true| Pulse --> Icon
    Pred -->|false| Skip["no pulse · count + open panel still refresh"]
```

The committed category is the ESCALATED type, computed once before the dedup check so the
fresh-insert and dedup-bump paths report the SAME category: a credential/PII label wins over the
raw type. Passing the raw `primary` instead would let a re-copied password report as `.text` and
pulse even when the user muted `.credential`, a leak; escalating keeps the per-category mute honest
on both paths.

### Security invariants

- **One fixed visual for every category.** ui-14 changes only WHETHER `pulseCapture()` is called,
  never HOW the pulse looks. The category is consumed at the `AppDelegate` gate and never reaches
  `MenuBarController`: `pulseCapture()` stays parameterless and `MenuBarIconState.capturing` takes no
  category input, so a distinct "credential captured" pulse a shoulder-surfer could read is
  structurally impossible. `MenuBarIconStateTests` pins the exact base glyph + badge so changing the
  capturing visual must consciously update that test.
- **Metadata only across the seam.** `onCapture` carries the `PrimaryType` enum, never a preview,
  bytes, or any content. The settings observer logs a count form ("Setting changed: Animated
  categories +N -M") through the existing `changeMessages(since:)` path, never the category names.
  The capture-time path adds no new log line.
- **No silent behavior change on upgrade.** The additive decode loads all-on for an existing user,
  so muting a category is always an explicit opt-out.
- **A muted category still captures.** Muting only stops the icon pulse; the clip is still stored,
  counted, and shown in history, and the open panel still refreshes.

### Tests

`SettingsStoreTests` pins the round-trip of a category subset and the back-compat load (a
pre-feature blob loads every category animating). `AppSettingsChangeMessagesTests` pins the
count-form log line and the field-count tripwire (now 30 stored properties, so a new field can't
silently dodge the change-logging coverage). `CaptureCoordinatorTests` pins that `onCapture`
reports the escalated committed type on both the insert and dedup-bump paths.
`MenuBarIconStateTests` pins the fixed capturing visual. The General-tab checklist render and the
live greying are verified by hand in the running app.

---
*Generated: 2026-06-27*
*Based: Sources/CopyNestUI/Settings/{PermissionsViewModel,PermissionsTab,SettingsView}.swift, Sources/CopyNestApp/{AppDelegate,CopyNestApp}.swift, Sources/CopyNestCore/Capture/PasteboardAccess.swift, Sources/CopyNestCore/Security/AccessibilityPermission.swift, Tests/CopyNestUITests/{PermissionsViewModelTests,SettingsSectionTests}.swift, docs/plan/ui-13-permissions-settings-detailed.md*
*Prompt: Document ui-13 (Settings ▸ Permissions pane) as shipped: the SettingsSection shell + selectionDefaultsKey deep-link seam, the headless PermissionsViewModel (probes → published → pure section builders), the four permission groups and who controls each grant, the PermissionsTab controls, the two metadata-only log lines, and the metadata-only security invariants.*

*Updated: 2026-06-28*
*Based: Sources/CopyNestCore/Models/Settings.swift (captureAnimationCategories + shouldAnimateCapture), Sources/CopyNestCore/Capture/CaptureCoordinator.swift (the onCapture PrimaryType seam + escalated committedType), Sources/CopyNestApp/AppDelegate.swift (handleCaptureCommitted(category:)), Sources/CopyNestUI/Settings/{SettingsView,CaptureAnimationCategoryList}.swift, Tests/CopyNestCoreTests/{SettingsStoreTests,AppSettingsChangeMessagesTests,CaptureCoordinatorTests}.swift, Tests/CopyNestUITests/MenuBarIconStateTests.swift, docs/plan/ui-14-capture-animation-by-category-detailed.md*
*Prompt: Document ui-14 (capture-animation by category) as shipped: the captureAnimationCategories Set<PrimaryType> field (all-on default, additive decode) under the master toggle, the pure shouldAnimateCapture(for:) gate, the General-tab per-category checklist + shared CaptureAnimationCategoryList label/enabled helpers + categoryToggleBinding, the onCapture seam carrying the escalated committed PrimaryType, and the same-visual security rule (category never reaches MenuBarController).*

*Updated: 2026-07-19*
*Based: Sources/CopyNestUI/Settings/PermissionsViewModel.swift (clipboardStatus/clipboardDetail/clipboardLogPhrase), Sources/CopyNestCore/Capture/PasteboardAccess.swift, docs/plan/fix-12-pasteboard-access-default-mapping.md*
*Prompt: fix-12 added a fifth PasteboardAccess case, systemDefault, and the clipboard row's three exhaustive switches gained a case for it. Added the missing row to the pip/detail mapping table, which only covered the four cases that existed when this doc was generated.*

*Updated: 2026-07-24*
*Based: docs/components/settings-arch.md (new, fix-17)*
*Prompt: Cross-link the new settings-arch component doc (per-field decode resilience behind the fields this window edits).*

*Updated: 2026-07-25*
*Based: docs/components/screen-capture-exclusion-arch.md (new, fix-22)*
*Prompt: Cross-link the new screen-capture-exclusion-arch component doc behind the always-on "screen-capture exclusion" Permissions-pane row.*
