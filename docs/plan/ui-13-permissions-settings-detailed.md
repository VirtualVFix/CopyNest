# UI 13 · Permissions settings: detailed implementation plan

**Track:** UI  **Order:** 13  **Status:** Done* (2026-06-27; user live pass pending)  **Depends on:** U1 (settings foundation), U9 (the `SettingsSection` sidebar nav it extends, shipped), U12 (the folder-access re-grant flow it surfaces, shipped), feature-16 (the `AppLog` shim it writes two lines to, shipped), plus the shipped permission seams `AccessibilityPermission`, `PasteboardAccess`, `FolderAccess`, `LoginItemController`.
**Companion to:** `docs/plan/ui-13-permissions-settings.md` (scope + done-criteria).

This expands the ui-13 light plan into a build-ready plan against HEAD (`2d57b5a`). ui-13 is a UI
consolidation: one Settings section that inventories every permission and capability CopyNest
touches, shows each one's live status, and lets the user grant or revoke what the app actually
controls. For the permissions macOS owns (Accessibility, clipboard read), the app cannot grant or
revoke in-process, so the row shows status and deep-links to the right System Settings pane. It adds
NO new entitlement, NO new TCC permission, and NO new persisted setting; it surfaces what already
exists.

One sentence frames it: **a headless `PermissionsViewModel` (mirroring `LogsViewModel`) re-reads the
live permission probes on appear/activation and exposes four grouped row sets (app-managed,
system-managed, always-on, not-in-use); the `PermissionsTab` renders them, binds app-managed toggles
to their existing `AppSettings` fields, and routes system-managed rows to a deep-link or the one-time
Accessibility prompt, with two metadata-only `AppLog` lines for the deep-link open and a detected
grant/revoke.**

## Current state (read before building; reuse, don't rebuild)

What already exists at HEAD that this plan consumes:

- **The Accessibility status block already lives in `GeneralTab`** (`SettingsView.swift`, the "When I
  pick an item" section, lines ~194-213). It shows a checkmark/triangle from
  `AccessibilityPermission.isGranted` and an "Open System Settings…" button opening
  `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`, but only when
  `autoPasteEnabled` is on. This plan MOVES that block to Permissions (light-plan step 4) and leaves
  the auto-paste preference radio in General.
- **The watched-folder list + re-grant flow ship** (`WatchedFoldersList.swift`, `FolderAccess`). The
  list editor (add/remove/grant) stays in Settings ▸ Capture; Permissions shows folder-access HEALTH
  and a re-grant shortcut, then links to Capture to edit. One editor, no drift.
- **The `selectedSection` deep-link seam exists**: `@AppStorage("settings.selectedSection")` in
  `SettingsView` persists the sidebar choice, and `AppDelegate.openSettings()` opens the hand-hosted
  window. This plan adds a thin `openSettings(to:)` helper so a future ui-15/ui-12 permission notice
  can land directly on this pane.
- **The `LogsTab` / `LogsViewModel` pattern is the template to mirror** (`Settings/LogsViewModel.swift`,
  `Settings/LogsTab.swift`, the `makeLogsViewModel()` factory in `AppDelegate`, the
  `makeLogsViewModel:` param threaded through `SettingsView.init` + `SettingsRoot`). Copy this seam
  shape verbatim: a `@MainActor ObservableObject` VM with injected dependencies, pure static helpers
  the tests exercise without a view, a dumb `*Tab` view holding a `@StateObject`, an AppDelegate
  factory wiring the real probes, and a `ContentUnavailableView` fallback when the factory returns nil
  before bootstrap.
- **`SettingsSection` already has `.logs` appended LAST** with three guard tests
  (`SettingsSectionTests.testLogsIsLastCase`, `testAllCasesInSpecOrder`,
  `testExistingRawValuesUnchangedAfterAppendingLogs`). `.permissions` must be inserted so all three
  still hold (design decision 1).
- **The permission probes are all shipped and headless-shaped:** `AccessibilityPermission.isGranted`
  / `.prompt()`; `PasteboardAccess(_:)` mapping the 15.4+ `NSPasteboard.AccessBehavior`;
  `FolderAccess.isAccessible(bookmark:)`; `LoginItemController.isEnabled`. Each becomes an injected
  closure on the VM so tests pass fakes.
- **App-managed toggle writes already log + reconcile.** Every app-managed field in this pane
  (`launchAtLogin`, `captureClipboardImages`, `screenshotAutoCaptureEnabled`,
  `requireTouchIDForCredentials`, `deniedBundleIDs`, `watchedFolders`, `autoPasteEnabled`) is covered
  by `AppSettings.changeMessages(since:)`, which `AppDelegate.update(settings:)` emits to the log; and
  `launchAtLogin` additionally calls `loginItems.reconcile(enabled:)` there. So a toggle in this pane
  writes through the same `$settings.<field>` → `update(settings:)` path and needs no per-toggle
  wiring.

**Did any Permissions UI already land?** No. Commit `168327a` ("add screenshot auto-capture toggle
and move to secure functionality") added the menu-bar popover screenshot toggle (ui-16) and the
Move-to-Secure reclassify (feature-14 / ui-17), plus the ui-15/ui-16/ui-17 light plans. It touched no
Settings section and added no permissions surface. Subsequent commits (`e3a5a0a`, `2d57b5a`) shipped
the ui-19 Logs section. The Permissions section is unbuilt; this is a green field beside an existing
sidebar.

## The grant/revoke reality (the constraint everything else follows from)

**macOS apps cannot grant or revoke a TCC permission in-process.** This is the load-bearing fact. An
app can only:

- **Trigger** the system prompt the first time (Accessibility via
  `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`, wrapped by
  `AccessibilityPermission.prompt()`).
- **Read** current status for some permissions (Accessibility: `AXIsProcessTrusted()`; clipboard:
  `NSPasteboard.general.accessBehavior` on 15.4+).
- **Deep-link** the user to the right System Settings pane.

It cannot flip the grant itself, cannot re-prompt once the user has answered, and is never notified
the instant a grant is revoked in System Settings. So "grant or revoke" splits by ownership, and the
UI must be honest about which kind each row is:

| Class | Who owns the grant | What the row offers | Examples |
|---|---|---|---|
| **App-managed** | CopyNest | A real toggle / add / remove that takes effect immediately | Launch at login, watched folders, auto-paste preference, image capture, Touch-ID reveal, per-app ignore |
| **System-managed** | macOS (TCC) | Live status + "Open System Settings…" (+ the one-time request for Accessibility) | Accessibility, clipboard access |
| **Always-on** | Built into the app | Read-only "on" with one line of why; no toggle | Sandbox, Keychain + Secure Enclave, screen-capture protection, recording-mask detection |
| **Not in use yet** | Forward-declared | Read-only "inactive, enables iCloud sync later"; no toggle | network.client, CloudKit, iCloud container, app groups |

The cardinal rule: **the app never claims it granted something it didn't.** A system-managed row
reflects the OS truth on every read, never a local optimistic flag.

## Permission inventory (authoritative; statuses from PROGRESS.md / README.md)

| Capability | Class | Status today | Code seam |
|---|---|---|---|
| App Sandbox | Always-on | Shipped | `CopyNest.entitlements` (`com.apple.security.app-sandbox`) |
| Clipboard access (`accessBehavior`, 15.4+) | System-managed | Shipped (F7) | `Capture/PasteboardAccess.swift`, `PasteboardSnapshotting.pasteboardAccess` |
| Accessibility (gates auto-paste ⌘V) | System-managed | Shipped (F2 / fix-01) | `Security/AccessibilityPermission.swift`, `Security/AutoPaster.swift` |
| Launch at login (`SMAppService`) | App-managed | Shipped (F2) | `LoginItem/LoginItemController.swift`, `AppSettings.launchAtLogin` |
| Watched-folder access (security-scoped bookmarks) | App-managed | Shipped + ui-12 re-grant | `Security/FolderAccess.swift`, `Capture/ScreenshotWatcher.swift`, `AppSettings.watchedFolders` |
| Auto-paste preference | App-managed | Shipped | `AppSettings.autoPasteEnabled` (its OS half is Accessibility, above) |
| Clipboard-image capture | App-managed | Shipped (ui-12) | `AppSettings.captureClipboardImages` |
| Screenshot folder watch | App-managed | Shipped | `AppSettings.screenshotAutoCaptureEnabled` |
| Touch-ID reveal gate | App-managed | Shipped (F5) | `AppSettings.requireTouchIDForCredentials`, `Security/AuthGate.swift` |
| Per-app ignore list | App-managed | Shipped | `AppSettings.deniedBundleIDs` |
| Keychain + Secure Enclave master key | Always-on | Shipped (F11) | `Security/MasterKeyStore.swift`, `Security/SecureEnclaveMasterKeyStore.swift`, `keychain-access-groups` |
| Screen-capture protection | Always-on | Shipped | `Security/ScreenCapturePolicy.swift`, `Panel/PanelWindow.swift` |
| Screen-recording detection (no permission) | Always-on | Shipped (fix-02) | `Security/ScreenRecordingDetector.swift` (CGWindowList; no Screen Recording TCC) |
| Global hotkey ⌥⌘V (no permission) | Always-on (rebind in Keyboard tab) | Shipped (F2) | `KeyboardShortcuts`, the Keyboard tab |
| network.client | Not in use yet | Forward-declared (F12 blocked) | `CopyNest.entitlements` |
| CloudKit / iCloud container | Not in use yet | Forward-declared (F12 blocked) | `CopyNest.entitlements` |
| application-groups | Not in use yet | Forward-declared | `CopyNest.entitlements` |

Notes that matter for the UI copy:

- **In-app notices use NO OS permission.** ui-12's `NoticeCenter` is purely in-app (badge / popover /
  panel banner); there is deliberately no `UNUserNotificationCenter`. Do NOT add an OS "Notifications"
  permission row (non-goals).
- **Screen-recording detection needs no permission** - it reads `CGWindowList` owner names only,
  never window contents, specifically to avoid the Screen Recording TCC prompt. The row says "on, no
  permission needed." CopyNest never requests Screen Recording, so there is no actionable Screen
  Recording row (the URL is listed in the deep-link table only for completeness).
- **Keychain / Secure Enclave / sandbox** have no user-facing toggle by design; they are
  informational transparency rows.

## The design decisions, locked

1. **`SettingsSection.permissions` is inserted at index 6, between `.keyboard` and `.logs`.** This is
   the only position that keeps the two shipped enum-stability guards passing: `.logs` STAYS last
   (`testLogsIsLastCase`), and the existing six raw values + their `prefix(6)` order stay unchanged
   (`testExistingRawValuesUnchangedAfterAppendingLogs`). Raw values are strings, not ordinals, so a
   user's persisted `selectedSection` cannot shift; only the new case's title/symbol/rawValue maps and
   the exact-order test need updating. Thematically the section would read well right after Security,
   but inserting mid-array would break the `prefix(6)` guard, so it goes after Keyboard; sidebar order
   is cosmetic since persistence is by rawValue. Final order:
   `[.general, .view, .capture, .security, .sync, .keyboard, .permissions, .logs]`.

2. **All logic lives in a headless `PermissionsViewModel`; the view is dumb.** Mirroring
   `LogsViewModel`, the VM is the unit-testable seam: it holds the live status reads, re-reads them on
   appear/activation, builds the four grouped row sets (pure given the statuses), owns the deep-link
   URLs, the one-time Accessibility request, and the two metadata-only log lines. Its dependencies are
   injected closures so tests pass fakes with no live OS: `accessibilityGranted`, `clipboardAccess`
   (returning the Core `PasteboardAccess` enum, the 15.4 gate confined to the default), `loginItemEnabled`,
   `folderStatuses`, `settingsSnapshot`, `requestAccessibilityPrompt`, `openURL`, and an `AppLogging`
   (default `NoopAppLog()`). The view (`PermissionsTab`) only renders published rows, binds the
   app-managed toggles, and forwards taps.

3. **App-managed rows reuse existing `AppSettings` bindings; nothing new is persisted.** A toggle row
   binds the view's `$settings.<field>` (the U1 path → `update(settings:)` → log + login-item
   reconcile). The VM exposes only the row STRUCTURE + on/off STATUS; the view maps `row.id` → the
   concrete binding. Mirroring the SAME field in two places is the accepted, drift-free pattern already
   shipped for `screenshotAutoCaptureEnabled` (Capture tab + menu-bar popover): same source of truth,
   no second copy of the value. No `PermissionsViewModel` v1 field is added to `AppSettings`.

4. **System-managed rows reflect OS truth, read live, never persisted.** Accessibility maps
   `accessibilityGranted()` to ✓ Granted / ⚠ Not granted; clipboard maps `clipboardAccess()` to ✓
   Allowed / ◔ Ask / ⚠ Denied, and below 15.4 (`.unknown`) renders the neutral "Managed by macOS
   15.4+", never "denied." This honesty is a security invariant (a wrong "denied" or a stale "granted"
   misleads the user about their own clipboard).

5. **Status refresh runs on appear and on app re-activation.** OS state can change while the window is
   open (the user grants Accessibility in System Settings and tabs back). `PermissionsTab` calls
   `viewModel.onAppear()` and re-reads on `NSApplication.didBecomeActiveNotification` (the app regains
   focus exactly when the user returns from System Settings). The re-read is `viewModel.refresh()`, the
   unit-tested seam.

6. **Two metadata-only log lines, both from the VM via the injected `AppLogging`.** The app-managed
   toggle writes already log through `changeMessages`; this pane adds only (a) "Opened System Settings:
   `<name>`" when a deep-link is opened, and (b) a detected grant/revoke on a refresh
   ("Accessibility permission granted" / "revoked", "Clipboard access set to …"). The first read is
   the baseline and never logs a "change"; only a value that differs from the prior read logs, exactly
   once. Both lines are metadata only (a permission name + its new status), never content.

7. **No screen-capture exclusion, no new capability.** The pane shows only permission names and
   statuses, never clipboard content, so the Settings window keeps its default `sharingType`. The
   always-on Secure-Enclave / screen-capture rows are informational only; this pane never adds a toggle
   that could weaken them (the only capture-protection override stays the `#if DEBUG`
   `ScreenCapturePolicy` and must not surface here).

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Insert `case permissions` at index 6 (`general, view, capture, security, sync, keyboard, permissions, logs`); add its `title` ("Permissions") + `systemImage` ("checkmark.shield"); add a `static let selectionDefaultsKey = "settings.selectedSection"` and use it in `@AppStorage`; add the `.permissions` case to `detail(for:)` rendering `PermissionsTab(viewModel:)` with a `ContentUnavailableView` fallback; thread an injected `makePermissionsViewModel: @MainActor () -> PermissionsViewModel?` into `SettingsView.init` (defaulted `{ nil }`). Remove the Accessibility status block from `GeneralTab` (step 5), leaving the auto-paste radio + a one-line pointer to Permissions. |
| `Sources/CopyNestUI/Settings/PermissionsViewModel.swift` **(new)** | The headless seam: `@MainActor ObservableObject`. The injected probes, the `@Published` live statuses, `onAppear()`/`refresh()`/`requestAccessibility()`/`openSystemSettings(for:)`, and the pure static builders (`buildGroups`, the per-row status maps, the deep-link URL constants + `systemSettingsURL(for:)`, the clipboard log phrase, `FolderAccessSummary`). Plus the row model enums/structs (`PermissionGroup`, `PermissionRowID`, `PermissionStatus`, `PermissionControl`, `PermissionRow`, `PermissionGroupSection`, `WatchedFolderHealth`). |
| `Sources/CopyNestUI/Settings/PermissionsTab.swift` **(new)** | The dumb view: a grouped `Form`, one `Section` per `PermissionGroup`, rendering each `PermissionRow` by its `control` (toggle bound to `$settings.<field>` via a `row.id` switch; the system-settings deep-link button; the Accessibility Request… button; the folder-health summary + Re-grant + Manage…; the ignore-count + Edit…; the read-only rows). Owns the `@StateObject PermissionsViewModel`; calls `viewModel.onAppear()` and re-reads on `NSApplication.didBecomeActiveNotification`. |
| `Sources/CopyNestApp/AppDelegate.swift` | Add `func makePermissionsViewModel() -> PermissionsViewModel?` (nil before bootstrap, like `makeLogsViewModel`) wiring the real probes: `accessibilityGranted: { AccessibilityPermission.isGranted }`, `clipboardAccess` (the 15.4-gated `NSPasteboard.general.accessBehavior` read, the default already does this), `loginItemEnabled: { [weak self] in self?.loginItems.isEnabled ?? false }`, `folderStatuses: { [weak self] in self?.watchedFolderHealth() ?? [] }`, `settingsSnapshot: { [weak self] in self?.settings ?? .default }`, `log: self.appLog ?? NoopAppLog()`. Add `func openSettings(to section: SettingsSection)` that writes `SettingsSection.selectionDefaultsKey` then calls `openSettings()`. Add a small `watchedFolderHealth()` helper mapping `settings.watchedFolders` through `FolderAccess.isAccessible(bookmark:)`. |
| `Sources/CopyNestApp/CopyNestApp.swift` | `SettingsRoot` passes `makePermissionsViewModel: { delegate.makePermissionsViewModel() }` into `SettingsView`. |
| `Tests/CopyNestUITests/SettingsSectionTests.swift` | Extend: add `.permissions` to `testAllCasesInSpecOrder` (new exact array), to `testEveryCaseHasNonEmptyTitle` ("Permissions"), `testEveryCaseHasSystemImage` ("checkmark.shield"), `testRawValuesAreStableForAppStorage` ("permissions"); confirm `testLogsIsLastCase` and the `prefix(6)` guard still hold; add `testSelectionDefaultsKeyMatchesAppStorage`. |
| `Tests/CopyNestUITests/PermissionsViewModelTests.swift` **(new)** | The headless contract: the four groups' rows, the live-status maps from injected fakes, the deep-link targets, refresh-on-appear recompute, the first-read-no-log + detected-change-logs-once behavior, the open-deep-link log, the request-then-refresh, and the no-content security guard. See Test plan. |
| `docs/feature-implementation.md` | The Permissions row Planned → Shipped; note it consolidates existing seams, adds no entitlement/TCC. |
| `docs/ui-design.md` §8 | Add a Settings ▸ Permissions subsection (status SHIPPED) with the grouped mockup; note the Accessibility block moved out of General. |
| `docs/design.md` §7.5 | Cross-reference: the entitlement status table is what the Permissions pane surfaces to the user. |
| `docs/plan/PROGRESS.md` | Add the ui-13 entry + the new test count. |

**Untouched on purpose:** `WatchedFoldersList` (the single folder editor; Permissions links to it, does
not duplicate it), the capture/skip path, `NoticeCenter` (this pane reads no notice state in v1; the
ui-12 folder-access notice will later call `openSettings(to: .permissions)`), `CopyNest.entitlements`
(no new entitlement), the other six tab bodies (General only loses its Accessibility block).

## Step 1 · `SettingsSection.permissions`, inserted at index 6

```swift
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, view, capture, security, sync, keyboard, permissions, logs   // permissions before logs

    /// The @AppStorage key for the persisted sidebar selection. Exposed as a constant so the
    /// deep-link helper (openSettings(to:)) and @AppStorage write the SAME string (no drift).
    static let selectionDefaultsKey = "settings.selectedSection"

    var title: String {
        switch self {
        // ...existing...
        case .permissions: return "Permissions"
        case .logs:        return "Logs"
        }
    }

    var systemImage: String {
        switch self {
        // ...existing...
        case .permissions: return "checkmark.shield"
        case .logs:        return "list.bullet.rectangle"
        }
    }
}
```

And in `SettingsView`: `@AppStorage(SettingsSection.selectionDefaultsKey) private var selectedSection`.
The `detail(for:)` case:

```swift
case .permissions:
    if let viewModel = makePermissionsViewModel() {
        PermissionsTab(settings: $settings, viewModel: viewModel)
    } else {
        ContentUnavailableView("Permissions unavailable", systemImage: "checkmark.shield")
    }
```

Why index 6 and not the end: `.logs` must stay `allCases.last` (its shipped guard), and the original
six must keep their `prefix(6)` order + raw values (its shipped guard). Inserting between `.keyboard`
and `.logs` satisfies both; only `testAllCasesInSpecOrder` (the exact array) plus the title/symbol/raw
maps gain the new case.

## Step 2 · `PermissionsViewModel` (the headless seam) + the row model

The row model is pure data the view renders:

```swift
public enum PermissionGroup: Int, CaseIterable, Identifiable {
    case appManaged, systemManaged, alwaysOn, notInUse
    public var id: Int { rawValue }
    public var title: String {
        switch self {
        case .appManaged:    return "Managed by CopyNest"
        case .systemManaged: return "Managed by macOS"
        case .alwaysOn:      return "Always on"
        case .notInUse:      return "Not in use yet"
        }
    }
}

public enum PermissionRowID: String {
    case launchAtLogin, autoPaste, captureImages, watchFolders, touchIDReveal, ignoredApps   // app-managed
    case accessibility, clipboard                                                            // system-managed
    case sandbox, encryption, screenCaptureProtection, recordingMask                         // always-on
    case iCloudSync                                                                          // not-in-use
}

/// What the row's status pip says. `.unavailable` is the honest pre-15.4 clipboard state ("Managed by
/// macOS 15.4+"), NEVER rendered as denied. `.info` is an always-on / not-in-use row.
public enum PermissionStatus: Equatable { case on, off, attention, ask, unavailable, info }

public enum PermissionControl: Equatable {
    case toggle                      // app-managed; the view binds $settings.<field> by row id
    case systemSettings              // Open System Settings deep-link only
    case requestAndSystemSettings    // Accessibility: Request… + Open System Settings
    case folderHealth(FolderAccessSummary)   // summary + Re-grant + Manage…
    case ignoreCount(Int)            // count + Edit…
    case readOnly                    // always-on / not-in-use
}

public struct PermissionRow: Identifiable, Equatable {
    public let id: PermissionRowID
    public let group: PermissionGroup
    public let title: String
    public let detail: String                 // one-line "why", metadata only
    public let status: PermissionStatus
    public let control: PermissionControl
    public let systemImage: String
    public let systemSettingsURL: String?     // the deep-link for system rows, nil otherwise
    public let logName: String                // metadata-only name for the "Opened System Settings: X" line
}

public struct PermissionGroupSection: Identifiable, Equatable {
    public let group: PermissionGroup
    public let rows: [PermissionRow]
    public var id: Int { group.rawValue }
}

public struct WatchedFolderHealth: Equatable { public let displayName: String; public let isAccessible: Bool }

public struct FolderAccessSummary: Equatable {
    public let total: Int
    public let needingAccess: Int
    public static let empty = FolderAccessSummary(total: 0, needingAccess: 0)
    public init(from statuses: [WatchedFolderHealth]) {
        total = statuses.count
        needingAccess = statuses.filter { !$0.isAccessible }.count
    }
    public init(total: Int, needingAccess: Int) { self.total = total; self.needingAccess = needingAccess }
}
```

The view model:

```swift
@MainActor
public final class PermissionsViewModel: ObservableObject {
    // Live, re-read on appear / app re-activation. Never persisted (the OS owns these).
    @Published public private(set) var accessibility = false
    @Published public private(set) var clipboard: PasteboardAccess = .unknown
    @Published public private(set) var loginItemOn = false
    @Published public private(set) var folderSummary: FolderAccessSummary = .empty

    private let accessibilityGranted: () -> Bool
    private let clipboardAccess: () -> PasteboardAccess
    private let loginItemEnabled: () -> Bool
    private let folderStatuses: () -> [WatchedFolderHealth]
    private let settingsSnapshot: () -> AppSettings
    private let requestAccessibilityPrompt: () -> Bool
    private let openURL: (URL) -> Void
    private let log: AppLogging

    // The first read is the baseline, not a "detected change", so it never logs a grant/revoke line.
    private var hasReadOnce = false

    public init(
        accessibilityGranted: @escaping () -> Bool = { AccessibilityPermission.isGranted },
        clipboardAccess: @escaping () -> PasteboardAccess = { PermissionsViewModel.systemClipboardAccess() },
        loginItemEnabled: @escaping () -> Bool = { false },
        folderStatuses: @escaping () -> [WatchedFolderHealth] = { [] },
        settingsSnapshot: @escaping () -> AppSettings = { .default },
        requestAccessibilityPrompt: @escaping () -> Bool = { AccessibilityPermission.prompt() },
        openURL: @escaping (URL) -> Void = { NSWorkspace.shared.open($0) },
        log: AppLogging = NoopAppLog()
    ) { /* store deps */ }

    public func onAppear() { refresh() }

    public func refresh() {
        let newAccessibility = accessibilityGranted()
        let newClipboard = clipboardAccess()
        if hasReadOnce {
            if newAccessibility != accessibility {
                log.info("permissions", newAccessibility
                         ? "Accessibility permission granted" : "Accessibility permission revoked")
            }
            if newClipboard != clipboard {
                log.info("permissions", "Clipboard access \(Self.clipboardLogPhrase(newClipboard))")
            }
        }
        accessibility = newAccessibility
        clipboard = newClipboard
        loginItemOn = loginItemEnabled()
        folderSummary = FolderAccessSummary(from: folderStatuses())
        hasReadOnce = true
    }

    public func requestAccessibility() { _ = requestAccessibilityPrompt(); refresh() }

    public func openSystemSettings(for row: PermissionRow) {
        guard let url = URL(string: row.systemSettingsURL ?? Self.privacyRootURL) else { return }
        openURL(url)
        log.info("permissions", "Opened System Settings: \(row.logName)")   // metadata only
    }

    /// The four grouped row sets the view renders. Pure given the published statuses + the settings
    /// snapshot, so it unit-tests with injected fakes and no view.
    public var sections: [PermissionGroupSection] {
        Self.buildSections(accessibility: accessibility, clipboard: clipboard, loginItemOn: loginItemOn,
                           folderSummary: folderSummary, settings: settingsSnapshot())
    }

    // The 15.4 gate is confined to this default, so the VM body never touches AppKit version checks.
    static func systemClipboardAccess() -> PasteboardAccess {
        if #available(macOS 15.4, *) { return PasteboardAccess(NSPasteboard.general.accessBehavior) }
        return .unknown
    }
}
```

`buildSections`, the per-row status maps, the deep-link URL constants, and `clipboardLogPhrase` are all
pure statics (next section), so the whole row-building + status-mapping surface is unit-tested without a
window.

## Step 3 · The grouped rows, statuses, and deep-link URLs (pure)

`buildSections` assembles the four `PermissionGroupSection`s from the current statuses + settings
snapshot. Each row's `status` and `control` derive purely:

**App-managed group** (`status` reflects the live read / the settings field; `control == .toggle` except
where noted):

| Row | Title | Status source | Control | Detail |
|---|---|---|---|---|
| `launchAtLogin` | "Launch at login" | `loginItemOn` (OS state, NOT the flag) → `.on`/`.off` | `.toggle` (binds `$settings.launchAtLogin`) | "Start CopyNest when you log in." |
| `autoPaste` | "Auto-paste into the active app" | `settings.autoPasteEnabled` → `.on`/`.off` | `.toggle` (binds `$settings.autoPasteEnabled`) | "Needs Accessibility (see below)." |
| `captureImages` | "Capture clipboard images" | `settings.captureClipboardImages` | `.toggle` | "Screenshots and copied images." |
| `watchFolders` | "Watch folders for screenshots" | `settings.screenshotAutoCaptureEnabled` | `.folderHealth(folderSummary)` | "N folders · M need access." |
| `touchIDReveal` | "Require Touch ID to reveal secrets" | `settings.requireTouchIDForCredentials` | `.toggle` | "Same setting as Security." |
| `ignoredApps` | "Ignored apps" | `.info` | `.ignoreCount(settings.deniedBundleIDs.count)` | "Never capture from these apps." |

**System-managed group:**

| Row | Title | Status map | Control | URL |
|---|---|---|---|---|
| `accessibility` | "Accessibility" | `accessibility ? .on : .attention` | `.requestAndSystemSettings` | `Self.accessibilityURL` |
| `clipboard` | "Clipboard access" | `Self.clipboardStatus(clipboard)` | `.systemSettings` | `Self.clipboardURL` |

`clipboardStatus(_:)`: `.allow → .on`, `.ask → .ask`, `.deny → .attention`, `.unknown → .unavailable`.
The `.unavailable` row renders "Managed by macOS 15.4+", never "denied" (the honesty invariant).

**Always-on group** (all `status == .info`, `control == .readOnly`):

| Row | Title | Detail |
|---|---|---|
| `sandbox` | "Runs sandboxed" | "Every file and network access is gated by the App Sandbox." |
| `encryption` | "History encrypted on this Mac" | "Key in the Keychain, hardware-wrapped by the Secure Enclave." |
| `screenCaptureProtection` | "Windows hidden from screen capture" | "The panel and popover never appear in a recording." |
| `recordingMask` | "Masks while your screen is recorded" | "Detected with no Screen Recording permission." |

**Not-in-use group** (`status == .info`, `control == .readOnly`):

| Row | Title | Detail |
|---|---|---|
| `iCloudSync` | "iCloud sync (CloudKit)" | "Off until end-to-end-encrypted sync ships (feature-12)." |

**Deep-link URL constants** (on `PermissionsViewModel`):

```swift
static let accessibilityURL = "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"
static let privacyRootURL   = "x-apple.systempreferences:com.apple.preference.security?Privacy"
// v1 ships the Privacy & Security ROOT for clipboard: a per-pane "Privacy_Pasteboard" anchor is not
// reliably documented across macOS 15.4 vs 26, so we open the root and label the button "Open Privacy &
// Security…". Verify a specific anchor on-device before asserting it (do not ship an unverified URL).
static let clipboardURL = privacyRootURL
```

| Pane | Candidate URL | Status |
|---|---|---|
| Accessibility | `…?Privacy_Accessibility` | Verified (already used in GeneralTab) |
| Clipboard / pasteboard | `…?Privacy` (root) shipped; `…?Privacy_Pasteboard` candidate | Root verified; pane anchor UNVERIFIED, live-check before use |
| Screen Recording | `…?Privacy_ScreenCapture` | Listed for completeness; CopyNest requests no Screen Recording, so no actionable row |

**`clipboardLogPhrase(_:)`** (for the detected-change line, metadata only):
`.allow → "set to always allow"`, `.ask → "set to ask"`, `.deny → "set to never allow"`,
`.unknown → "unavailable"`.

## Step 4 · `PermissionsTab` (the dumb view) + status refresh

```swift
struct PermissionsTab: View {
    @Binding var settings: AppSettings
    @StateObject private var viewModel: PermissionsViewModel

    init(settings: Binding<AppSettings>, viewModel: PermissionsViewModel) {
        _settings = settings
        _viewModel = StateObject(wrappedValue: viewModel)
    }

    var body: some View {
        Form {
            ForEach(viewModel.sections) { section in
                Section(section.group.title) {
                    ForEach(section.rows) { row in rowView(row) }
                }
            }
        }
        .onAppear { viewModel.onAppear() }
        // OS state can change while the window is open; the app regains focus exactly when the user
        // returns from System Settings, so re-read then. refresh() is the unit-tested seam.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            viewModel.refresh()
        }
    }
}
```

`rowView(_:)` renders by `row.control`:

- `.toggle` → a `Toggle(row.title, isOn: binding(for: row.id))`, where `binding(for:)` is a small
  switch over `PermissionRowID` returning the matching `$settings.<field>`. So the write flows through
  `update(settings:)` (logs via `changeMessages`, reconciles the login item for `launchAtLogin`).
- `.requestAndSystemSettings` → the status pip + "Request…" (`viewModel.requestAccessibility()`) +
  "Open System Settings…" (`viewModel.openSystemSettings(for: row)`).
- `.systemSettings` → the status pip + "Open Privacy & Security…" (`viewModel.openSystemSettings(for:
  row)`). Below 15.4 the pip reads "Managed by macOS 15.4+".
- `.folderHealth(summary)` → "`total` folders · `needingAccess` need access" + "Re-grant" (reuse the
  ui-12 `FolderAccess.presentPicker()` flow via an AppDelegate hook, or jump to Capture) + "Manage…"
  (deep-link to Capture: write `SettingsSection.selectionDefaultsKey = "capture"`).
- `.ignoreCount(n)` → "`n` apps" + "Edit…" (jump to Capture, where the deny-list editor lives).
- `.readOnly` → a static ✓/info pip + the one-line detail. No control.

The status pip is a small icon+label driven by `PermissionStatus` (`.on` green check, `.attention`
orange triangle, `.ask` neutral, `.unavailable`/`.info` muted). It carries no content.

## Step 5 · Move the Accessibility block out of `GeneralTab`

Remove the `if settings.autoPasteEnabled { HStack { … AccessibilityPermission.isGranted … Open System
Settings… } }` block (SettingsView.swift ~lines 200-212). Keep the auto-paste preference radio. Replace
the removed block with a one-line pointer so General doesn't lose the thread:

```swift
if settings.autoPasteEnabled {
    Text("Auto-paste needs Accessibility. See Settings ▸ Permissions for its status.")
        .font(.callout).foregroundStyle(.secondary)
}
```

Now the Accessibility GRANT status lives only in Permissions (single home, no drift); General keeps the
auto-paste PREFERENCE.

## feature-16 logging hooks

Per the light plan's "Logging (feature-16)" section:

- **App-managed toggles need no wiring.** Every toggle in this pane writes an `AppSettings` field, and
  `AppSettings.changeMessages(since:)` already covers `launchAtLogin` ("Launch at login on/off"),
  `captureClipboardImages` ("Clipboard image capture …"), `screenshotAutoCaptureEnabled` ("Screenshot
  folder watch …"), `requireTouchIDForCredentials` ("Touch ID for credentials …"), `autoPasteEnabled`
  ("Auto-paste …"), `deniedBundleIDs` ("Deny list +N -M"), and `watchedFolders` ("Watched folder
  added/removed …"). `AppDelegate.update(settings:)` emits each as an `AppLog.info("settings", …)`. The
  field-count tripwire test guards that every field is covered.
- **Two new app-action lines, both metadata-only `AppLog` `.info` from the VM** (design decision 6):
  1. `openSystemSettings(for:)` → `"Opened System Settings: \(row.logName)"` (e.g. "Opened System
     Settings: Accessibility"). Category "permissions".
  2. `refresh()` detecting a TCC change → `"Accessibility permission granted"` / `"… revoked"`, or
     `"Clipboard access \(clipboardLogPhrase(...))"` (e.g. "Clipboard access set to never allow").
     Category "permissions". The first read is the baseline and logs nothing.
- These pair with the future ui-15 permission notices (which log their own post/resolve transitions
  through `noticeCenter.onLog`); this pane logs the user's deep-link / detected-grant actions.
  Metadata only: a permission name + its status, never clipboard content. They surface in the shipped
  Settings ▸ Logs Timeline (ui-19) as ordinary `.app` rows under the "permissions" category.

## Security / invariants (must hold)

- **No new entitlement, no new TCC permission, no new persisted setting.** This pane only reads/links
  existing ones. An OS Notifications permission, Screen Recording, or any new capability is out of
  scope (non-goals).
- **The app states OS truth, not optimism.** System-managed rows render the live read every refresh;
  `loginAtLogin`'s status reads `loginItemEnabled()` (OS state), not the settings flag. When the
  clipboard read is unavailable (pre-15.4 → `.unknown`), the row says "Managed by macOS 15.4+", never
  "denied". A persisted "granted" flag that goes wrong is the bug this rule prevents.
- **Revoke really revokes for app-managed rows.** Launch-at-login off routes through
  `update(settings:)` → `loginItems.reconcile(enabled: false)` → `SMAppService.unregister()`; a folder
  removed (via the Capture editor this pane links to) drops its security-scoped bookmark. A flipped
  flag that leaves the capability live is a bug.
- **Nothing logged with content.** The two new lines and the `changeMessages` lines are metadata only
  (a permission name + status, deny-list counts, folder names). No row, status, log line, or export
  touches clipboard content. There is no decrypt path anywhere in this pane.
- **The suppression invariant is untouched.** This pane never reads or writes
  `AppSettings.suppressedNotices`; the General "Show all notifications again" reset stays where it is.
- **Always-on guarantees stay informational.** No toggle here can weaken the sandbox, the Secure
  Enclave key wrap, or screen-capture protection. The only capture-protection override remains the
  `#if DEBUG` `ScreenCapturePolicy` and must not surface in this pane.
- **No screen-capture exclusion needed.** The window holds no clipboard content, so it keeps the
  default `sharingType` (state by absence: this plan touches no `ScreenCapturePolicy` / window-sharing
  code).

## Non-goals (explicit)

- **No OS notification permission.** CopyNest's notices are in-app by design (ui-12); this section adds
  no `UNUserNotificationCenter`.
- **No new capability.** Touch-ID reveal, login item, folder watch, image capture, sync all keep their
  current behavior; this is a consolidated view + controls, not a feature expansion.
- **Not the watched-folder editor.** Adding/removing the LIST of folders stays in Capture
  (`WatchedFoldersList`); Permissions shows health + a re-grant shortcut and links to Capture. One
  editor, no drift. The per-app ignore list is likewise count + "Edit…" → Capture, not a second editor.
- **No CloudKit work.** Sync rows are read-only placeholders until feature-12 unblocks.

## Test plan

XCTest, UI target. The headless surface is `PermissionsViewModel` + its pure statics + the extended
`SettingsSection`; the actual rendering, the `NSWorkspace.open`, the system prompt, and the live
grant/revoke refresh are handed to the user. The VM tests inject fakes for every probe (no live OS),
and a recording `AppLogging` spy to assert the metadata-only lines. Security-relevant tests are marked.

### `SettingsSectionTests.swift` (extended)

| # | Test | Locks in |
|---|---|---|
| P1 | `testAllCasesInSpecOrder` (updated) | `allCases == [.general, .view, .capture, .security, .sync, .keyboard, .permissions, .logs]`. |
| P2 | `testPermissionsHasTitleAndSymbol` | `.permissions.title == "Permissions"`, `systemImage == "checkmark.shield"` (non-empty). |
| P3 | `testPermissionsRawValueStableAndLogsStillLast` | `.permissions.rawValue == "permissions"` round-trips; `allCases.last == .logs`; `allCases.prefix(6).map(\.rawValue)` unchanged (the existing guards still hold). |
| P4 | `testSelectionDefaultsKeyMatchesAppStorage` | `SettingsSection.selectionDefaultsKey == "settings.selectedSection"` (the deep-link helper and `@AppStorage` share one constant). |

### `PermissionsViewModelTests.swift` (new)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testAppManagedGroupRows` | grouping | the `.appManaged` section's row ids are exactly `launchAtLogin, autoPaste, captureImages, watchFolders, touchIDReveal, ignoredApps`. |
| 2 | `testSystemManagedGroupRows` | grouping | the `.systemManaged` section's rows are exactly `accessibility, clipboard`. |
| 3 | `testAlwaysOnGroupRows` | grouping | the `.alwaysOn` rows are `sandbox, encryption, screenCaptureProtection, recordingMask`, all `status == .info`, all `control == .readOnly`. |
| 4 | `testNotInUseGroupRow` | grouping | the `.notInUse` section has the `iCloudSync` row, `status == .info`, `.readOnly`. |
| 5 | `testAccessibilityStatusFromProbe` | status map (**security**) | `accessibilityGranted = true` → accessibility row `.on`; `false` → `.attention`; control `.requestAndSystemSettings`. |
| 6 | `testClipboardStatusMapsEachPasteboardAccess` | status map (**security**) | `.allow → .on`, `.ask → .ask`, `.deny → .attention`, `.unknown → .unavailable`; the `.unknown` row's detail says "Managed by macOS 15.4+", never "denied". |
| 7 | `testLoginItemStatusReflectsOSStateNotFlag` | honesty (**security**) | `loginItemEnabled = true` while `settingsSnapshot().launchAtLogin == false` → launchAtLogin row `.on` (reads OS, not the flag). |
| 8 | `testWatchedFolderHealthSummary` | folder health | inject 2 folders, 1 inaccessible → watchFolders row `control == .folderHealth(FolderAccessSummary(total: 2, needingAccess: 1))`. |
| 9 | `testAccessibilityDeepLinkTarget` | deep-link | accessibility row `systemSettingsURL == "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"`. |
| 10 | `testClipboardDeepLinkTarget` | deep-link | clipboard row `systemSettingsURL == PermissionsViewModel.privacyRootURL` and is non-nil and a valid `URL`. |
| 11 | `testRefreshRecomputesStatuses` | refresh-on-appear | flip the injected accessibility fake between `onAppear()` and a second `refresh()` → the accessibility row status updates accordingly. |
| 12 | `testFirstRefreshLogsNoDetectedChange` | honesty (**security**) | a single `onAppear()` (first read) emits NO grant/revoke line to the spy log. |
| 13 | `testDetectedGrantLogsOnceMetadataOnly` | logging (**security**) | accessibility false→true across two refreshes → exactly one spy line, `.info`, category "permissions", message "Accessibility permission granted", and the message contains no content/no path. |
| 14 | `testDetectedRevokeLogs` | logging | true→false → one "Accessibility permission revoked" line. |
| 15 | `testClipboardAccessChangeLogs` | logging | clipboard `.ask`→`.deny` across refreshes → one "Clipboard access set to never allow" line; `.allow`/`.ask`/`.unknown` map to their phrases. |
| 16 | `testOpenSystemSettingsOpensURLAndLogs` | deep-link + log (**security**) | `openSystemSettings(for: accessibilityRow)` calls the injected `openURL` spy once with the Accessibility URL AND logs one "Opened System Settings: Accessibility" line (metadata only). |
| 17 | `testRequestAccessibilityCallsPromptThenRefreshes` | request flow | `requestAccessibility()` invokes the injected prompt spy once and re-reads status (a fake that flips after the prompt → the row becomes `.on`). |
| 18 | `testIgnoredAppsCountFromSettings` | app-managed count | `settingsSnapshot().deniedBundleIDs` of size 3 → ignoredApps row `control == .ignoreCount(3)`. |
| 19 | `testNoRowCarriesClipboardContentAndNoNewSettingsField` | guard (**security**) | building all four sections from fakes touches no clipboard content (every row field is a fixed label / status / URL / count); assert the VM adds no `AppSettings` field (or, if a future nudge `Bool` is added, the AppSettings back-compat decode test covers it). |

### Handed to the user (live pass)

- The actual Permissions render (the four grouped sections, the status pips, the deep-link + Request
  buttons, the folder-health summary).
- Grant/revoke Accessibility in System Settings and tab back → the row flips on app re-activation
  (design decision 5), and one "granted"/"revoked" line lands in Settings ▸ Logs.
- On a 15.4+ machine, deny clipboard access → the clipboard row reflects it; on a pre-15.4 machine, it
  reads "Managed by macOS 15.4+".
- Toggle launch-at-login → confirm the login item actually registers/unregisters (the OS state, not
  just the flag) and a "Launch at login on/off" line lands in the log.
- Re-grant a stale watched folder from the folder-health row; "Manage…"/"Edit…" jump to Capture.
- A deep-link landing: from a (future) ui-12/ui-15 permission notice, `openSettings(to: .permissions)`
  opens Settings on this pane.

Suite baseline is **~667** test functions at HEAD (`2d57b5a`; `Tests/` count). This adds 4 enum cases
(extending `SettingsSectionTests`) + 19 VM cases ≈ **+23**. No ripple expected: the additions are one
new section + one new VM + the General-tab block move (the auto-paste radio + pointer keep General's
behavior).

## Done-criteria checklist

Refined from `ui-13-permissions-settings.md` "Done when", each checkable by a test or a clear manual
step.

- [ ] **A Permissions section is in the sidebar** and lists every capability grouped by who controls
      the grant (app-managed / system-managed / always-on / not-in-use). *Verify:* enum tests P1-P3 +
      VM tests 1-4 + the live render.
- [ ] **App-managed rows grant/revoke in place and the OS state really changes** (launch-at-login
      off unregisters the login item; the folder/ignore editors live in Capture and Permissions links
      to them). *Verify:* VM test 7 (OS-state honesty) + the live login-item toggle.
- [ ] **System-managed rows show accurate live status and open the correct System Settings pane;
      Accessibility can trigger the one-time request prompt.** *Verify:* VM tests 5, 6, 9, 10, 16, 17 +
      the live grant/deny pass.
- [ ] **Revoking in System Settings is reflected** (status refreshes on appear / app re-activation);
      the app never claims a grant it doesn't have. *Verify:* VM tests 6, 11, 12 + the live revoke pass.
- [ ] **Opening a deep-link and a detected grant/revoke each emit one metadata-only `AppLog` line**
      (permission name + status, never content). *Verify:* VM tests 13-16.
- [ ] **The Accessibility status block moved out of General** into Permissions; General keeps the
      auto-paste radio + a pointer. *Verify:* code review + the live General/Permissions check.
- [ ] **No new entitlement, no new TCC permission, nothing logged with content; the suppress invariant
      untouched; the window keeps its default `sharingType`.** *Verify:* VM test 19 + the Security
      section + `CopyNest.entitlements` unchanged.
- [ ] **`swift build` (0 warnings) and `swift test` green (~690).**

## Risks / open questions (recommendation first; act, don't block)

1. **The clipboard "Open System Settings…" pane anchor is unverified.** Recommend ship the Privacy &
   Security ROOT URL (`…?Privacy`) labeled "Open Privacy & Security…" in v1; a per-pane
   `Privacy_Pasteboard` anchor is not reliably documented across macOS 15.4 vs 26. Verify a specific
   anchor on-device and upgrade only if it works; never assert an unverified URL (test 10 pins whatever
   constant ships, the on-device check confirms it lands in the right place).
2. **App re-activation as the refresh trigger.** `NSApplication.didBecomeActiveNotification` fires
   whenever the app regains focus, which over-fires slightly (any app switch, not only returning from
   System Settings). The refresh is a handful of cheap reads (no I/O), so over-firing is harmless and
   simpler than tracking the System Settings round-trip. If it ever shows in profiling, debounce; not a
   correctness issue.
3. **Mirroring app-managed toggles in two places.** `touchIDReveal` and the folder/image toggles also
   live in Security/Capture. This is the accepted drift-free pattern (same `$settings.<field>` source
   of truth, already shipped for `screenshotAutoCaptureEnabled` across Capture + the popover), not a
   second copy of the value. Stated so a reviewer doesn't read it as duplication.
4. **`loginItemEnabled` default is `{ false }`.** The VM's convenience default can't read the real OS
   state (that needs `LoginItemController`, which the AppDelegate owns), so the factory MUST inject
   `{ self.loginItems.isEnabled }`. The default exists only so the unit tests construct a VM without an
   app; a missed injection would show launch-at-login always off (caught by the live pass).
5. **No live automation this loop.** The render, the system prompt, the deep-link open, and a live
   grant/revoke are the user's checks (the standing preference: ask before any
   `copynest-ui-automation` pass). The headless logic (the only unit-testable part) is fully covered.

---
*Generated: 2026-06-27*
*Based: docs/plan/ui-13-permissions-settings.md (source light plan), docs/plan/ui-19-settings-logs-detailed.md (format/depth/voice model), docs/design.md §6/§6.5/§7.5, docs/ui-design.md §8, CLAUDE.md §5-§7, source at HEAD 2d57b5a: Sources/CopyNestUI/Settings/{SettingsView,LogsViewModel,LogsTab,WatchedFoldersList}.swift, Sources/CopyNestUI/LoginItem/{LoginItemController,LoginItemManaging}.swift, Sources/CopyNestCore/Security/{AccessibilityPermission,FolderAccess}.swift, Sources/CopyNestCore/Capture/PasteboardAccess.swift, Sources/CopyNestCore/Models/Settings.swift, Sources/CopyNestCore/Logging/{AppLog,LogReading}.swift, Sources/CopyNestCore/Notifications/{NoticeCenter,NoticeAction,UserNotice}.swift, Sources/CopyNestApp/AppDelegate.swift (makeLogsViewModel/handleNoticeAction/update(settings:)/openSettings/grantWatchedFolderAccess), Tests/CopyNestUITests/SettingsSectionTests.swift, commit 168327a (confirmed: no permissions UI landed)*
*Prompt: Expand the ui-13 light plan into an implementation-ready plan: SettingsSection.permissions inserted at index 6 (keeping the .logs-is-last + first-six-unchanged guards), a headless PermissionsViewModel mirroring LogsViewModel (injected accessibility/clipboard/login-item/folder-health probes + AppLogging) that re-reads on appear/activation and builds four grouped row sets (app-managed toggles / system-managed status+deep-link / always-on informational / not-in-use), moving the Accessibility block out of GeneralTab, two metadata-only AppLog lines (deep-link opened + detected grant/revoke), the selectedSection deep-link helper, and a headless-first test plan; no new entitlement/TCC/persisted setting, metadata only.*
