# UI 13 · Permissions settings — detailed

**Track:** UI  **Order:** 13  **Status:** Planned (2026-06-22)  **Depends on:** U1, U9, U12, plus the shipped seams `AccessibilityPermission`, `PasteboardAccess`, `FolderAccess`, `LoginItemController`.

This expands `ui-13-permissions-settings.md`. It is a UI consolidation plan: one
Settings section that inventories every permission CopyNest touches, shows live status,
and lets the user grant/revoke what the app actually controls. It adds no new
entitlement, no new TCC permission, and changes no capture behaviour.

## Why now

Permission state is scattered and partly invisible today:

- The **Accessibility** status + "Open System Settings…" deep-link lives buried in the
  General tab, only visible when auto-paste is on (`SettingsView.swift`, `GeneralTab`,
  the "When I pick an item" section).
- **Watched-folder** access is managed in Capture; its health (granted vs stale) only
  surfaces as a ui-12 permission notice after it breaks.
- **Clipboard access** (`NSPasteboard.accessBehavior`, macOS 15.4+) is read during
  capture and can hard-stop it (`.alwaysDeny` → the `accessDenied` skip), but the user
  has no in-app indication that's why capture went quiet.
- **Keychain / Secure Enclave**, **sandbox**, **screen-capture protection**, and
  **screen-recording detection** are security guarantees the product is built on, yet
  there's nowhere a privacy-minded user can confirm they're on.

A clipboard manager's whole pitch is "your clipboard stays private and under your
control." A single honest Permissions panel is the surface that proves it.

## The grant/revoke reality (the constraint everything else follows from)

**macOS apps cannot grant or revoke a TCC permission in-process.** This is the load-
bearing fact. An app can:

- **Trigger** the system prompt the first time (Accessibility via
  `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])`).
- **Read** current status for some permissions (Accessibility: `AXIsProcessTrusted()`;
  clipboard: `NSPasteboard.general.accessBehavior` on 15.4+).
- **Deep-link** the user to the right System Settings pane.

It cannot flip the grant itself, cannot re-prompt once the user has answered, and is
never notified the instant a grant is revoked in System Settings. So "grant or revoke"
splits by ownership, and the UI must be honest about which kind each row is:

| Class | Who owns the grant | What the row offers | Examples |
|---|---|---|---|
| **App-managed** | CopyNest | A real toggle / add / remove that takes effect immediately | Launch at login, watched folders, auto-paste preference, image capture, Touch-ID lock, per-app ignore |
| **System-managed** | macOS (TCC) | Live status + "Open System Settings…" (+ one-time request where allowed) | Accessibility, clipboard access |
| **Always-on** | Built into the app | Read-only "on" with one line of why; no toggle | Sandbox, Keychain + Secure Enclave, screen-capture protection, recording detection |
| **Not in use yet** | Forward-declared | Read-only "inactive, enables iCloud sync later"; no toggle | network.client, CloudKit, iCloud container, app groups |

The cardinal rule: **the app never claims it granted something it didn't.** A
system-managed row reflects the OS truth, never a local optimistic flag.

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
| Touch-ID lock / reveal gate | App-managed | Shipped (F5) | `AppSettings.requireTouchIDOnOpen` / `requireTouchIDForCredentials` / `idleLockSeconds`, `Security/AuthGate.swift` |
| Per-app ignore list | App-managed | Shipped | `AppSettings.deniedBundleIDs` |
| Keychain + Secure Enclave master key | Always-on | Shipped (F11) | `Security/MasterKeyStore.swift`, `Security/SecureEnclaveMasterKeyStore.swift`, `keychain-access-groups` |
| Screen-capture protection | Always-on | Shipped | `Security/ScreenCapturePolicy.swift`, `Panel/PanelWindow.swift` |
| Screen-recording detection (no permission) | Always-on | Shipped (fix-02) | `Security/ScreenRecordingDetector.swift` (CGWindowList; no Screen Recording TCC) |
| Global hotkey ⌥⌘V (no permission) | Always-on (rebind in Keyboard tab) | Shipped (F2) | `KeyboardShortcuts`, the Keyboard tab |
| network.client | Not in use yet | Forward-declared (F12 blocked) | `CopyNest.entitlements` |
| CloudKit / iCloud container | Not in use yet | Forward-declared (F12 blocked) | `CopyNest.entitlements` |
| application-groups | Not in use yet | Forward-declared | `CopyNest.entitlements` |

Notes that matter for the UI copy:

- **In-app notices use NO OS permission.** ui-12's `NoticeCenter` is purely in-app
  (badge / popover / panel banner); there is deliberately no `UNUserNotificationCenter`.
  Do not add an OS "Notifications" permission row — see non-goals.
- **Screen-recording detection needs no permission** — it reads `CGWindowList` owner
  names only, never window contents, specifically to avoid the Screen Recording TCC
  prompt. The row says "on, no permission needed."
- **Keychain / Secure Enclave / sandbox** have no user-facing toggle by design; they're
  informational transparency rows.

## Section design

### Layout

A `PermissionsTab` rendered as a grouped `Form`, one `Section` per class, in this order
so the actionable rows are first:

```
┌─ Permissions ─────────────────────────────────────────────┐
│  Managed by CopyNest                                       │
│   ⌫  Launch at login                          [ on  ▢ ]    │
│   ⌫  Auto-paste (⌘V into the active app)      [ on  ▢ ]    │
│   ⌫  Capture clipboard images                 [ on  ▢ ]    │
│   ⌫  Watch folders for screenshots            [ on  ▢ ]    │
│       2 folders · 1 needs access   [Re-grant] [Manage…]    │
│   ⌫  Require Touch ID to reveal secrets       [ on  ▢ ]    │
│   ⌫  Ignored apps                             3   [Edit…]  │
│                                                            │
│  Managed by macOS                                          │
│   ⚠  Accessibility — needed for auto-paste                 │
│       Not granted        [Request…] [Open System Settings] │
│   ✓  Clipboard access                                      │
│       Allowed (macOS 15.4+)         [Open System Settings] │
│                                                            │
│  Always on (no action needed)                              │
│   ✓  Runs sandboxed                                        │
│   ✓  History encrypted; key in Keychain + Secure Enclave   │
│   ✓  Windows hidden from screen capture                    │
│   ✓  Masks while your screen is recorded                   │
│                                                            │
│  Not in use yet                                            │
│   ·  iCloud sync (CloudKit) — off until sync ships         │
└────────────────────────────────────────────────────────────┘
```

### Per-row spec

- **App-managed toggle**: binds to its existing `AppSettings` field via `$settings.<x>`
  (the U1 binding path → `AppDelegate.update` → `SettingsStore.save`). Flipping
  launch-at-login off must reach `LoginItemController.reconcile(enabled:)` so the login
  item is actually unregistered, not just the flag flipped (the F2 lesson: the OS state
  is the durable record). Watched folders surface a one-line health summary plus
  **Re-grant** (reuse `FolderAccess.presentPicker()` from ui-12) and **Manage…** (jump to
  the Capture tab's `WatchedFoldersList`, the single editor — no duplicate list here).

- **System-managed status row**: an icon + sentence read live, never persisted.
  - Accessibility: `AccessibilityPermission.isGranted` → ✓ "Granted" / ⚠ "Not granted".
    **Request…** calls the prompting variant once; **Open System Settings…** opens
    `x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility`
    (already used in the General tab).
  - Clipboard access: gate the read behind `if #available(macOS 15.4, *)` and map
    `PasteboardAccess` → ✓ Allowed / ◔ Ask / ⚠ Denied. Below 15.4 the value is
    `.unknown`; render "Managed by macOS 15.4+" with no scary state. **Open System
    Settings…** target: the Privacy & Security → (clipboard) pane. The exact URL scheme
    differs across macOS 15 vs 26 and must be **verified on-device** before shipping;
    if no reliable deep-link exists on the running OS, fall back to opening Privacy &
    Security root. Do not assert a URL this plan hasn't tested.

- **Always-on row**: a static ✓ + one plain sentence (why it's on). No control. These
  exist for trust, not configuration.

- **Not-in-use row**: a muted "·" + "off until iCloud sync ships." No control.

### Status reading + refresh

OS permission state can change while the window is open (the user grants Accessibility
in System Settings and tabs back). The section must re-read on:

1. `onAppear` of `PermissionsTab`.
2. The Settings window becoming key again (it loses key when the user visits System
   Settings). Reuse the activation-policy / window-key observer the Settings window
   already installs.

Keep status in `@State` refreshed by a small `refresh()` that re-queries the seams; do
not cache it in `AppSettings`. A live-but-slightly-stale read that corrects on focus is
the honest behaviour; a persisted "granted" flag that goes wrong is not.

### Deep-link to this section

ui-12's permission notice ("watched folder access lost") and a future "clipboard access
denied" advisory should be able to open Settings straight here. The sidebar selection is
`@AppStorage("settings.selectedSection")`, so the deep-link is: set that key to
`SettingsSection.permissions.rawValue`, then call `AppDelegate.openSettings()`. Add a
thin helper so notice actions don't poke UserDefaults directly.

## Data model & wiring

- **No new persisted `AppSettings` field is required.** App-managed rows reuse existing
  fields; system-managed status is read live. If a future iteration wants to remember
  "user dismissed the Accessibility nudge," add ONE `Bool` via the U1 non-breaking
  pattern (memberwise-init default + `decodeIfPresent ?? fallback` + `.default`), but
  the v1 of this section needs none.
- **New view:** `Settings/PermissionsTab.swift` (or inline in `SettingsView.swift`
  beside the other `*Tab` structs, matching the current file's convention). Pull the
  Accessibility status block out of `GeneralTab` and into here so there's one home;
  General keeps the auto-paste *preference* radio, Permissions owns the *grant* status.
- **Status helpers stay in `CopyNestCore`** where they already live
  (`AccessibilityPermission`, `PasteboardAccess`). The tab is the only new UI; no core
  security logic moves into `CopyNestUI`.
- **Deep-link helper:** a small function (AppDelegate or a `SettingsLauncher`-adjacent
  seam) `openSettings(to: .permissions)`.

## Security invariants (must hold)

- **No new entitlement, no new TCC permission.** This plan only reads/links existing
  ones. Adding an OS Notifications permission, Screen Recording, or anything new is out
  of scope (and would contradict the minimal-footprint design).
- **Never log permission *values* with content.** Status is metadata (granted/denied);
  fine to show, never tied to clipboard data. No content anywhere near this surface.
- **The app states OS truth, not optimism.** System-managed rows render the live read.
  If the read is unavailable (pre-15.4 clipboard), say "managed by macOS," never "denied."
- **Revoke must really revoke for app-managed rows.** Launch-at-login off →
  `SMAppService.unregister()`; folder removed → its security-scoped bookmark dropped and
  `startAccessingSecurityScopedResource` no longer called for it. A flipped flag that
  leaves the capability live is a bug.
- **Keep the screen-capture / Secure-Enclave guarantees as informational only.** Do not
  add a toggle that could weaken them; the only capture-protection override stays the
  `#if DEBUG`-gated `ScreenCapturePolicy` and must not surface here.

## Non-goals (explicit)

- **No OS notification permission.** CopyNest's notices are in-app by design (ui-12).
  This section does not introduce `UNUserNotificationCenter`. The General tab's "Show
  all notifications again" reset stays where it is (or is mirrored read-only).
- **No new capability.** Touch-ID lock, login item, folder watch, image capture, sync
  all keep their current behaviour; this is a consolidated *view + controls*, not a
  feature expansion.
- **Not the watched-folder editor.** Adding/removing the *list* of folders stays in
  Capture; Permissions shows health and a re-grant shortcut, then links to Capture to
  edit. One editor, no drift.
- **No CloudKit work.** Sync rows are read-only placeholders until F12 unblocks.

## Open decisions (recommendation first; act, don't block)

1. **Consolidate vs mirror the Accessibility block.** Recommend **move** it to
   Permissions (single home) and leave the auto-paste *preference* radio in General with
   a one-line "permission status is in Permissions" pointer. Mirroring in two places
   risks drift.
2. **Clipboard-access "Open System Settings…" URL.** Recommend ship the deep-link only
   if verified on the target OS; otherwise open Privacy & Security root and label the
   button "Open Privacy & Security…". Don't assert an unverified URL scheme.
3. **Show always-on / forward-declared rows at all?** Recommend **yes**, collapsed under
   their group headers — transparency is the point of the section for a security
   product, and it pre-empts "what is CloudKit doing in my entitlements" questions.
4. **Per-app ignore list editor.** Recommend Permissions shows the count + "Edit…" that
   opens the existing surface (or Capture), not a second editor here.

## Steps (implementation order)

1. Add `case permissions` to `SettingsSection` (title "Permissions", e.g.
   `checkmark.shield` symbol) and the `detail(for:)` switch arm.
2. Build `PermissionsTab` with the four grouped sections; wire app-managed toggles to
   their existing `AppSettings` bindings (confirm launch-at-login routes through
   `LoginItemController`).
3. Add the system-managed status rows reading `AccessibilityPermission` and (15.4-gated)
   `PasteboardAccess`, with the request + deep-link buttons.
4. Add `refresh()` on `onAppear` and on Settings-window-key, reusing the existing
   window observer.
5. Move the Accessibility status block out of `GeneralTab`; leave the auto-paste
   preference radio with a pointer to Permissions.
6. Add `openSettings(to: .permissions)` and point the ui-12 folder-access notice action
   at it.
7. Update `docs/ui-design.md` §8 and `docs/design.md` §7.5 cross-reference; update the
   `README.md` UI track table and `PROGRESS.md`.

## Testing

Unit-testable (no live UI):

- `SettingsSection.allCases` includes `.permissions`; `title` / `systemImage` are
  non-empty for every case (extend the existing section test if present).
- The status mapping is pure and tested: `PasteboardAccess` → row state for each of
  `.allow` / `.ask` / `.deny` / `.unknown`, and the pre-15.4 path resolves to the
  "managed by macOS" state, not "denied."
- Launch-at-login toggle off invokes `LoginItemController.reconcile(enabled: false)`
  (assert via the existing injectable `LoginItemManaging` spy from F2's tests).
- The deep-link helper sets `selectedSection` to `.permissions` before opening.
- Security guard: no permission row writes clipboard content anywhere; the section adds
  no new `AppSettings` field (or, if one is added, it round-trips via the back-compat test).

Live (user pass, no headless surface): grant/revoke Accessibility in System Settings and
confirm the row flips on window focus; deny clipboard access on a 15.4+ machine and
confirm the row reflects it; toggle launch-at-login and confirm the login item really
registers/unregisters; re-grant a stale watched folder from the row.

## Done when

- A **Permissions** section is in the sidebar and groups every capability by who controls
  the grant (app-managed / system-managed / always-on / not-in-use).
- App-managed rows grant/revoke in place and the OS state really changes (login item
  registered/unregistered, folder bookmark added/dropped).
- System-managed rows show live status, open the right System Settings pane, and
  Accessibility can fire the one-time request; nothing claims a grant it doesn't have.
- Revoking in System Settings is reflected on next focus.
- No new entitlement, no new TCC permission, nothing logged with content; `swift build`
  and `swift test` green.

## Find the detail

- `docs/design.md` §7.5 (entitlement status table), §6 (security conventions), §6.5
  (screen-capture protection)
- `docs/feature-implementation.md` (per-feature permission + App Store risk notes)
- `docs/ui-design.md` §8 (Settings), `docs/ui/ux-design.html` #11
- code: `Settings/SettingsView.swift`, `Settings/WatchedFoldersList.swift`,
  `Security/AccessibilityPermission.swift`, `Capture/PasteboardAccess.swift`,
  `Security/FolderAccess.swift`, `Security/AuthGate.swift`,
  `LoginItem/LoginItemController.swift`, `Capture/ScreenshotWatcher.swift`,
  `Models/Settings.swift`, `CopyNest.entitlements`
