# UI 12 · User notifications

**Track:** UI  **Order:** 12  **Status:** done* (2026-06-21; shipped with a third `clipboardCaptureFailed` kind, the `captureClipboardImages` opt-out setting, and the multi-representation capture fix. See `PROGRESS.md` and `ui-12-user-notifications-detailed.md`.)  **Depends on:** U8 (menu-bar icon badge + popover-entry seam), the shipped capture path (`CaptureCoordinator.onSkip`, `ScreenshotWatcher`, `Security/FolderAccess`)

## Goal

Tell the user when CopyNest skipped something or needs a decision, without ever
showing clipboard content. Two kinds: an **advisory** (something was skipped; the
user can mute it) and a **permission** notice (act, or a feature the user turned on
stays broken; never mutable).

## Steps

1. Core: a pure `NoticeDecision` plus a `NoticeCenter` (`@MainActor ObservableObject`)
   that receives notices, drops suppressed advisory kinds, dedupes, and publishes the
   current advisory/permission state.
2. Triggers: wire `CaptureCoordinator.onSkip(.oversizedImage)` and the `ScreenshotWatcher`
   size check to post the advisory; post the permission notice from the `ScreenshotWatcher`
   stale/denied-bookmark `catch` (today swallowed silently).
3. Surfaces (chosen forms: popover + panel banner): a menu-bar badge (amber advisory,
   red permission; permission outranks), a menu row for each, a popover card
   (`UserNoticeView`, What's-New styling), and a panel banner (the masked-recording
   banner slot).
4. Suppression: `AppSettings.suppressedNotices: Set<NoticeKind>` (advisory kinds only;
   permission kinds guard-rejected). "Don't show this again" on the advisory card writes
   it; a General-tab "Show all notifications again" reset clears it.
5. Permission actions: Grant Access… (re-bookmark via `FolderAccess.presentPicker()`),
   Stop watching (remove the folder), Later (defer; returns next launch).

## Needs

No new permission. Re-granting folder access reuses the existing security-scoped
bookmark flow (`com.apple.security.files.bookmarks.app-scope`). No network, no clipboard
content, nothing logged with content.

## Find the detail

- detailed plan: `docs/plan/ui-12-user-notifications-detailed.md`
- `docs/feature-implementation.md` §10 (User notifications), §F table
- `docs/ui/ux-design.html` #15, `docs/ui-design.md` §16, `docs/ui/gallery.html` (`#notifications`, full option set)
- `docs/design.md` §4 (the 10 MB image cap notification this fulfils)
- code (new): `CopyNestCore/Notifications/{UserNotice,NoticeCenter,NoticeDecision}.swift`,
  `CopyNestUI/Notifications/UserNoticeView.swift`; the banner in `Panel/HistoryPanelView.swift`;
  `Models/Settings.swift` (`suppressedNotices`); triggers in `Capture/CaptureCoordinator.swift`
  + `Capture/ScreenshotWatcher.swift`; badge/rows in `MenuBar/MenuBarController.swift`
  + `MenuBar/MenuBarIconState.swift`; re-grant via `Security/FolderAccess.swift`
  + `Settings/WatchedFoldersList.swift`

## Done when

- An image over 10 MB posts a suppressible advisory; "Don't show this again" silences
  that kind, and the choice survives relaunch.
- A stale/denied watched folder posts a non-suppressible permission notice with Grant /
  Stop watching / Later; granting resumes capture, and the notice cannot be muted.
- A notice never carries clipboard content, and the suppression guard (no permission
  kind can enter the set) is unit-tested.
- `swift build` and `swift test` green.
