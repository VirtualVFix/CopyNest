# UI 13 · Permissions settings

**Track:** UI  **Order:** 13  **Status:** Planned (2026-06-22)  **Depends on:** U1 (settings foundation), U9 (sidebar sections), U12 (folder-access re-grant flow), and the shipped permission seams (`AccessibilityPermission`, `PasteboardAccess`, `FolderAccess`, `LoginItemController`)

## Goal

One Settings section that lists every permission and capability CopyNest uses, shows
each one's live status, and lets the user grant or revoke what the app actually
controls. For the permissions macOS owns (Accessibility, clipboard access), the app
can't grant or revoke in-process, so the row shows status and deep-links to the right
System Settings pane. This adds no new permission or entitlement; it surfaces and
consolidates what already exists.

## Steps

1. Add a `permissions` case to `SettingsSection` (sidebar) and a `PermissionsTab` content view.
2. Group the rows by who controls the grant:
   - **App-managed** (real toggles / actions): launch at login, watched-folder access
     (add / remove / re-grant), auto-paste preference, clipboard-image capture,
     screenshot folder watch, Touch-ID lock options, per-app ignore list.
   - **System-managed** (status + "Open System Settings…", no in-app grant):
     Accessibility (gates auto-paste), clipboard access (`NSPasteboard.accessBehavior`,
     macOS 15.4+).
   - **Always-on / informational** (no toggle, shown for transparency): App Sandbox,
     Keychain + Secure Enclave master key, screen-capture protection, screen-recording
     detection.
   - **Not in use yet** (forward-declared for sync): network client, CloudKit / iCloud
     container, app groups — shown inactive until sync ships (F12).
3. Each system-managed row reads its live status (`AccessibilityPermission.isGranted`,
   `PasteboardAccess` gated to macOS 15.4+) and offers a deep-link; Accessibility also
   offers the one-time system request prompt.
4. Make Permissions the canonical place to see what's granted: move the Accessibility
   status block out of the General tab and surface watched-folder access health here
   (leave folder LIST editing in Capture).
5. Let a caller deep-link Settings straight to this section (reuse the
   `@AppStorage("settings.selectedSection")` seam) so a ui-12 permission notice's
   "Review permissions" action can land here.

## Needs

No new permission, entitlement, or persisted setting. The app cannot grant or revoke a
TCC permission (Accessibility, clipboard) in-process; those rows are status + a System
Settings deep-link only. App-managed rows reuse the existing toggles and the ui-12
security-scoped bookmark flow. No network, no clipboard content, nothing logged.

## Find the detail

- detailed plan: `docs/plan/ui-13-permissions-settings-detailed.md`
- `docs/design.md` §7.5 (entitlement status table) and §6 (security conventions)
- `docs/feature-implementation.md` (per-feature permission + App Store risk notes)
- `docs/ui-design.md` §8 (Settings); `docs/ui/ux-design.html` #11
- code: `Settings/SettingsView.swift` (`SettingsSection`, `GeneralTab` Accessibility block),
  `Settings/WatchedFoldersList.swift`, `Security/AccessibilityPermission.swift`,
  `Capture/PasteboardAccess.swift`, `Security/FolderAccess.swift`,
  `LoginItem/LoginItemController.swift`, `Models/Settings.swift`

## Done when

- A **Permissions** section appears in the Settings sidebar and lists every capability
  the app uses, grouped by who controls it.
- App-managed permissions can be toggled or revoked in place (launch-at-login off
  unregisters the login item; removing a watched folder drops its bookmark).
- System-managed rows show accurate live status and open the correct System Settings
  pane; Accessibility can trigger the one-time request prompt.
- Revoking in System Settings is reflected (status refreshes when the section appears or
  the window re-activates); the app never claims it granted something it didn't.
- No new entitlement, no new TCC permission, nothing logged with content;
  `swift build` and `swift test` green.
