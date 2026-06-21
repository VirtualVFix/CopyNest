# UI 12 · User notifications: detailed implementation plan

**Track:** UI  **Order:** 25  **Status:** done* (2026-06-21; see `PROGRESS.md` for shipped deltas: a third `clipboardCaptureFailed` kind, an inline popover card + ✕-dismiss instead of a second NSPopover, the new `captureClipboardImages` setting, and the multi-representation capture fix)  **Depends on:** ui-08 (`MenuBarIconState` + `BadgeSpec`, the `updateState(...)` feed, the popover conditional-row pattern), ui-10 (the pure-`UpdateNotesDecision` shape, `WhatsNewView`, the `AppDelegate` window/observer pattern), infra-01/ui-01 (the `AppSettings` field-addition pattern + `SettingsStore`), the shipped screenshot relay (`ScreenshotWatcher`, `WatchedFolder`, `Security/FolderAccess`)
**Companion to:** `docs/plan/ui-12-user-notifications.md` (scope + done-criteria)

Implementation-ready plan for the **User notifications** surface (ux-design.html #15,
ui-design.md §16). One sentence frames it: **a pure `NoticeDecision` answers "present
this notice kind, given `suppressedNotices`?" and "which menu-bar badge wins?", while a
`@MainActor` `NoticeCenter` holds the live advisory/permission state that the menu bar,
the popover card, and the panel banner observe; two notice kinds exist (the 10 MB image
skip, advisory and suppressible; a watched-folder access loss, permission and never
suppressible), and the one hard invariant is that a permission kind can never enter
`suppressedNotices`.** This fulfils a promise already in the design: design.md §4 says
oversized images are "skipped with a one-line user notification", that notification is
the advisory here. Low security surface: no network, no new entitlement, no clipboard
content in a notice, nothing logged with content. The only real care is the suppression
guard and keeping the Core types UI-free and testable.

## Overview

What exists at HEAD that this plan builds on:

- **The advisory trigger is already a clean seam.** `CaptureCoordinator` defines a
  `SkipReason` enum including `.oversizedImage` (`Capture/CaptureCoordinator.swift:59-70`).
  When a captured image's bytes exceed `settings.maxImageBytes` it calls
  `noteSkip(.oversizedImage, [type]); return` (`:147-150`), and `noteSkip` forwards to an
  optional `onSkip` handler that is **nil in production today** (`:250-253`). The cap value
  is `maxImageBytes: 10 * 1024 * 1024` in `AppSettings.default` (`Models/Settings.swift:146`).
  This plan wires `onSkip` to the `NoticeCenter` instead of dropping it.
- **The permission trigger is a swallowed failure waiting for a signal.** `ScreenshotWatcher`
  resolves a watched folder's security-scoped bookmark and calls
  `startAccessingSecurityScopedResource()` in `startWatching()`; on a stale/denied bookmark
  the `catch` is empty with the comment "Bookmark stale or denied. Leave the entry out; the
  UI surfaces the failure", **but nothing surfaces it today** (`Capture/ScreenshotWatcher.swift:83-97`).
  There is also a second size check that silently drops oversized watched screenshots
  (`:132-135`). Both get a `NoticeCenter` callback.
- **`Security/FolderAccess.swift` already owns the grant + resolve plumbing.** `presentPicker()`
  runs the `NSOpenPanel` directory grant (`:12-26`); `resolve(bookmark:)` returns `(url, isStale)`
  (`:36-45`); `withAccess(to:)` brackets `start/stop` (`:47-52`). The "Grant Access…" action
  re-runs `presentPicker()` and re-bookmarks; "Stop watching" removes the folder. The watched
  list add/remove flow lives in `Settings/WatchedFoldersList.swift:28-61` and the model is
  `Capture/WatchedFolder.swift` (`id`, `displayName`, `bookmarkData`).
- **The menu-bar badge + popover rows are the ui-08/ui-10 pattern.** `MenuBarIconState`
  (`MenuBar/MenuBarIconState.swift:10-46`) is a pure enum (`idle`, `capturing`, `locked`,
  `syncBusy`, `updateAvailable`) with a `resolve(...)` precedence and a `symbol` → `BadgeSpec`
  (corner + tint) mapping; `BadgeSpec.Tint` has `capturing`/`neutral`/`accent`/`update`
  (`:51-63`). `MenuBarController.updateState(...)` (`:66-98`) is the one feed (it already carries
  `updateAvailable: Bool`, line 74) and `AppDelegate.refreshMenuBarCount()` assembles the call.
  The popover renders conditional rows: `if model.updateAvailable { commandRow("What's New", …) }`
  (`MenuBar/MenuBarPopoverContent.swift:44-49`), the "hide an entry whose feature doesn't exist"
  convention. This plan adds two tints and two conditional rows.
- **The card + window/observer template is ui-10.** `CopyNestUI/Updates/WhatsNewView.swift`
  is a SwiftUI card (460×420, an opt-out checkbox at `:45`). `AppDelegate.showWhatsNew()`
  (`App/AppDelegate.swift:816-852`) is the build-once `NSWindow(contentViewController:
  NSHostingController(rootView:))` pattern with the `.regular`↔`.accessory` activation flip
  (`:824-825`) and a per-window `willCloseNotification` observer (`:857-869`). The notice
  **popover** reuses the card body, anchored to the status item (not a window, the chosen
  form is popover, per the design decision).
- **The panel banner slot already exists.** `HistoryPanelView` renders
  `if viewModel.isMaskedForRecording { MaskedRecordingBanner() }` right after the category
  pills and before the list (`Panel/HistoryPanelView.swift:54-57`; the banner is a simple
  icon+text+bg HStack at `:388-401`). `isMaskedForRecording` is a `@Published` on
  `HistoryPanelViewModel` fed from an `AppDelegate` subscription. A notice banner follows the
  same shape: a `@Published` notice on the VM, a conditional banner above the list.
- **`AppSettings` is the established field-addition pattern.** `Models/Settings.swift`: declare
  the field, add `decodeIfPresent(...) ?? fallback.field` in `init(from:)`, add a defaulted
  memberwise-init parameter, assign it, and add it to `.default`. `SettingsStore` JSON-encodes
  `AppSettings` under `ai.copynest.settings.v1` (`Storage/SettingsStore.swift:26`). `suppressedNotices`
  is a real user preference (unlike `lastSeenVersion`, which got its own store), so it belongs here.
- **The pure-decision test pattern is `UpdateNotesDecisionTests`** (`Tests/CopyNestCoreTests/`):
  a matrix of inputs → asserted `Outcome` fields, no mocks. `SettingsStoreTests` shows round-trip
  + missing-key back-compat. `NoticeDecision` and the `suppressedNotices` persistence mirror both.

### The eight decisions, locked

1. **`NoticeKind` is a closed, string-raw-valued enum; severity is a property, not a parallel
   type.** `enum NoticeKind: String, Codable, CaseIterable { case oversizedImageSkipped,
   watchedFolderAccessLost }`. Each kind exposes `severity: NoticeSeverity` (`.advisory` /
   `.permission`) and `var isSuppressible: Bool { severity == .advisory }`. Suppression stores
   raw `String`s, so an unknown future raw value in an old blob decodes-and-ignores rather than
   crashing.
2. **`NoticeCenter` is a `@MainActor` `ObservableObject` in CopyNestCore, but the branching is a
   separate pure `NoticeDecision`.** `ObservableObject`/`@Published` need only Combine/Foundation,
   not UI, so Core stays UI-free. `NoticeDecision` is a pure `struct`/`enum` with static functions
   (`shouldPresent(kind:suppressed:) -> Bool`, `badge(for: [UserNotice]) -> NoticeSeverity?`) so the
   suppression and badge-precedence logic unit-test without a live center.
3. **`suppressedNotices: Set<String>` lives in `AppSettings`.** It is a user preference. Default
   `[]`. Persisted via the field-addition pattern; `decodeIfPresent ?? []`. It stores raw values of
   **advisory kinds only**.
4. **The suppression guard is an invariant, enforced in one place.** `NoticeCenter.suppress(_ kind:)`
   (and any settings mutation) does `guard kind.isSuppressible else { return }` before writing. A
   permission kind can never be added. This is a release blocker if violated (see Security note);
   a unit test pins it.
5. **Triggers inject via callbacks; Core never reaches up into UI.** `CaptureCoordinator` already
   has `onSkip`; `ScreenshotWatcher` gains an `onNotice: ((UserNotice) -> Void)?`. `AppDelegate`
   owns the single `NoticeCenter` and wires both callbacks to `noticeCenter.post(_:)`. The watcher
   and coordinator stay headless and testable.
6. **Chosen surfaces: popover + panel banner.** The menu-bar badge and the menu rows are the
   always-reachable entry points; clicking a row opens the popover card. The window form (explored
   in gallery.html) is dropped. The popover is an `NSPopover` anchored to the status button, hosting
   `UserNoticeView`; the banner is a conditional view in `HistoryPanelView`.
7. **Dedupe + auto-clear.** Advisory: repeated oversized skips collapse into one notice that counts
   ("N items not captured") and auto-clears when the popover/card is shown (mark-read), like the
   What's New badge clearing on view. Permission: one notice per `WatchedFolder.id`; it clears when
   access is restored or the folder is removed, and does NOT auto-clear on view (it persists until
   resolved). "Later" hides the current presentation but the badge/row stay and it re-posts next
   launch from the watcher's startup access check.
8. **Permission actions go through the existing folder plumbing; no new entitlement.** Grant Access…
   → `FolderAccess.presentPicker()` → re-`bookmark` → replace the folder's `bookmarkData` in settings
   → restart the watcher. Stop watching → remove the `WatchedFolder` (the existing remove path). Both
   resolve the notice.

## Files to change

New (CopyNestCore):
- `Notifications/UserNotice.swift`, `NoticeKind`, `NoticeSeverity`, `UserNotice` (kind + payload + Identifiable), the user-facing `title`/`message` computed from metadata only.
- `Notifications/NoticeDecision.swift`, pure `shouldPresent` + `badge(for:)` precedence.
- `Notifications/NoticeCenter.swift`, `@MainActor ObservableObject`: `post`, `suppress`, `dismiss`, `resolve`, published `advisory`/`permission` state; reads `suppressedNotices`, writes through a settings-mutation closure.

New (CopyNestUI):
- `Notifications/UserNoticeView.swift`, the popover card (advisory variant with the "Don't show this again" checkbox; permission variant with Grant / Stop watching / Later, no checkbox).
- `Panel/NoticeBanner.swift` (or inline in `HistoryPanelView`), the panel banner, amber/red.

Edit (CopyNestCore):
- `Models/Settings.swift`, add `suppressedNotices: Set<String>` (field-addition pattern).
- `Capture/ScreenshotWatcher.swift`, add `onNotice` callback; post on stale/denied bookmark (`:83-97`) and on the oversized watched image (`:132-135`).

Edit (CopyNestUI):
- `MenuBar/MenuBarIconState.swift`, extend the state + `BadgeSpec.Tint` for advisory (amber) + permission (red); add to `resolve(...)` precedence.
- `MenuBar/MenuBarController.swift`, add a notice signal to `updateState(...)`; map it to the icon state.
- `MenuBar/MenuBarPopoverContent.swift`, two conditional rows (advisory / permission) that open the popover card.
- `Settings/SettingsView.swift`, General-tab "Show all notifications again" reset (clears `suppressedNotices`).
- `Settings/WatchedFoldersList.swift`, expose a re-grant entry point reused by the permission card's "Grant Access…".

Edit (CopyNestApp):
- `App/AppDelegate.swift`, own the `NoticeCenter`; wire `CaptureCoordinator.onSkip` and `ScreenshotWatcher.onNotice` to it; feed the notice signal into `refreshMenuBarCount()` → `updateState(...)`; bridge the center's published state to the panel VM; present the popover from the status item on a row click / badge click.

## Implementation steps

### Step 1: `UserNotice.swift` (the model)
`NoticeKind` (String, Codable, CaseIterable), `NoticeSeverity { advisory, permission }`,
`NoticeKind.severity`, `NoticeKind.isSuppressible`. `UserNotice: Identifiable` carrying the
kind and a small payload: advisory → `(byteCount: Int, sourceApp: String?)`; permission →
`(folderID: UUID, folderDisplayName: String)`. `title`/`message` are computed from that
metadata only ("Screenshot not saved" / "Over the 10 MB capture limit"; "Folder access needed"
/ "CopyNest can't read \(folderDisplayName)"). No content field exists, by construction.

### Step 2: `NoticeDecision.swift` (the pure core)
`static func shouldPresent(kind: NoticeKind, suppressed: Set<String>) -> Bool` →
`kind.isSuppressible ? !suppressed.contains(kind.rawValue) : true` (permission kinds always
present). `static func badge(for notices: [UserNotice]) -> NoticeSeverity?` → `.permission` if
any permission notice is live, else `.advisory` if any advisory, else nil (permission outranks).
Pure; no I/O.

### Step 3: `NoticeCenter.swift` (the live state)
`@MainActor final class NoticeCenter: ObservableObject`. `@Published private(set) var advisory:
UserNotice?` and `@Published private(set) var permission: UserNotice?` (or small arrays if we
keep per-folder permission notices; v1 can collapse advisory to one + a count). `init` takes a
`settings: () -> AppSettings` getter and a `mutate: (inout AppSettings) -> Void` setter (so Core
never imports the store). `post(_:)` consults `NoticeDecision.shouldPresent`; drops suppressed
advisories; dedupes (advisory → coalesce + bump count; permission → keep one per folderID).
`suppress(_ kind:)` → `guard kind.isSuppressible`; add raw value via `mutate`. `dismiss` (Later /
✕) hides the current presentation without resolving. `resolve(_:)` clears a permission notice
(access restored / folder removed). `badgeSeverity` computes via `NoticeDecision.badge`.

### Step 4: `Settings.swift` (the one new field)
Add `public var suppressedNotices: Set<String>`; decoder
`self.suppressedNotices = try c.decodeIfPresent(Set<String>.self, forKey: .suppressedNotices)
?? fallback.suppressedNotices`; memberwise-init tail param `suppressedNotices: Set<String> = []`;
assign; `.default` gets `suppressedNotices: []`. (Only advisory raw values ever land here; the
guard lives in `NoticeCenter`/settings mutation, not in the model.)

### Step 5: trigger wiring, `ScreenshotWatcher.swift`
Add `var onNotice: ((UserNotice) -> Void)?`. In the `startWatching()` `catch` (`:83-97`), instead
of the empty body, call `onNotice?(.init(kind: .watchedFolderAccessLost, folderID: folder.id,
folderDisplayName: folder.displayName))`. In the oversized watched-image branch (`:132-135`), call
`onNotice?(.init(kind: .oversizedImageSkipped, byteCount: data.count, sourceApp: "Screenshot"))`
before the early return. No behaviour change beyond emitting the signal.

### Step 6: trigger wiring, `CaptureCoordinator` `onSkip` (no code change in Core)
`CaptureCoordinator.onSkip` already fires `.oversizedImage` (`:147-150`, `:250-253`). The wiring
is in `AppDelegate` (Step 9): set `onSkip = { reason, types in if case .oversizedImage = reason {
noticeCenter.post(.init(kind: .oversizedImageSkipped, byteCount: …, sourceApp: …)) } }`. Note the
current `onSkip` signature only carries the reason + types; if the byte count / source app aren't
in scope at the call site, extend `noteSkip` to pass them (small, additive). Confirm at
implementation time against `:250-253`.

### Step 7: menu-bar badge, `MenuBarIconState.swift` + `MenuBarController.swift`
Add notice states (or a single `notice(NoticeSeverity)` case, match the existing flat style with
two cases `noticeAdvisory` / `noticeActionNeeded` if associated values complicate the `symbol`
switch). Map advisory → amber corner badge (`#ff9f0a`, `exclamationmark` glyph), permission → red
(`#ff453a`). Extend `resolve(...)` precedence: **locked > capturing > permission > syncBusy >
advisory > updateAvailable > idle** (action-needed should be visible above a passive sync, but
never hide the security-relevant locked/capturing states). Add a `BadgeSpec.Tint` case for each.
Thread the `badgeSeverity` into `updateState(...)` (new optional param) the same way
`updateAvailable` is threaded.

### Step 8: menu rows + popover card, `MenuBarPopoverContent.swift` + `UserNoticeView.swift`
Popover model gains `advisory: Bool`/`permission: Bool` (or the notices). Add conditional rows
mirroring the What's New row: amber "1 item not captured…" and red "Action needed: folder access".
A click presents `UserNoticeView` in an `NSPopover` anchored to the status button. `UserNoticeView`
reuses the What's New card styling: advisory variant shows the message + a "Don't show this again"
toggle bound to `noticeCenter.suppress(.oversizedImageSkipped)` + a "Got it"; permission variant
shows the folder message + Grant Access… / Stop watching / Later (no toggle).

### Step 9: `AppDelegate.swift` (own the center, wire everything)
Create one `NoticeCenter(settings: { settingsStore.current }, mutate: { settingsStore.update($0) })`.
Set `captureCoordinator.onSkip` and `screenshotWatcher.onNotice` to `noticeCenter.post`. In
`refreshMenuBarCount()`, read `noticeCenter.badgeSeverity` and pass it through the existing
`updateState(...)` call. Bridge `noticeCenter.$advisory`/`$permission` to the panel VM's new
`@Published` notice (a Combine subscription, like the `recordingDetector?.$isRecording` one).
Implement the permission actions: Grant Access… → `FolderAccess.presentPicker()` → re-`bookmark`
→ replace `bookmarkData` for that folder in settings → restart the watcher → `noticeCenter.resolve`;
Stop watching → remove the `WatchedFolder` → restart → `resolve`.

### Step 10: panel banner, `HistoryPanelView.swift` + `HistoryPanelViewModel.swift`
VM gains `@Published var notice: UserNotice?` (fed from `AppDelegate`). In the view, after the
masked-recording banner, add `if let n = viewModel.notice { NoticeBanner(n, onSuppress:, onDismiss:,
onGrant:, onStopWatching:) }`. Amber for advisory (✕ dismisses this occurrence; the card's checkbox
is the "mute the kind"), red for permission (Grant… / Stop watching; ✕ is "Later", not mute).

### Step 11: Settings reset, `SettingsView.swift`
General tab, next to the Updates opt-out: a "Show all notifications again" button, enabled only when
`suppressedNotices` is non-empty, that clears the set (so suppression is never a one-way trap).

### Step 12: doc sync
Mark the surfaces SHIPPED in `ui-design.md` §2/§5.1/§16, `feature-implementation.md` §F/§10,
`ux-design.html` #15 status, and flip this plan + `PROGRESS.md` to done.

## Security / invariants note

- **A notice carries metadata only.** Type, byte count, source-app name, folder display name. There
  is no content field on `UserNotice`, by construction. A notice must never include clipboard text,
  an image, or a preview, and the message strings must never be logged with content. This is the
  same "never leak a secret into a side channel" rule the capture path already follows.
- **Permission notices are unsuppressible, enforced, not just intended.** `suppress(_:)` guards on
  `isSuppressible`; only `.advisory` kinds can enter `suppressedNotices`. Silencing a permission
  notice would quietly disable a feature the user turned on (the screenshot relay), so a guard miss
  is a release blocker. Unit-pinned.
- **No new entitlement, no debug bypass.** Re-granting folder access reuses the shipped
  security-scoped bookmark flow. No `#if DEBUG` escape hatch may force-mute a permission notice.
- **The popover/banner show only notice metadata**, so they need no `NSWindow.sharingType` /
  screen-capture exclusion (unlike the history panel, which already has it).

## Non-goals

- The window form of either notice (explored in gallery.html, dropped per the design decision).
- macOS Notification Center / `UNUserNotificationCenter` banners, these are in-app only (no new
  permission, no system prompt).
- A general notification inbox/history. Notices are transient; advisories auto-clear on read,
  permission notices clear on resolve. A persistent log is a possible follow-on.
- Localising the messages beyond the app's current language coverage.
- New notice kinds beyond the two (oversized text, denied-source captures, etc. can reuse the
  `NoticeKind` enum later).

## Test plan

### `NoticeDecisionTests.swift` (new, Core, ~10 cases)
- Advisory not suppressed → present; advisory in `suppressed` → not present.
- Permission with its raw value somehow in `suppressed` → STILL present (permission ignores the set).
- `badge(for:)`: empty → nil; advisory only → `.advisory`; permission only → `.permission`; both →
  `.permission` (precedence).

### `NoticeCenterTests.swift` (new, Core, ~8 cases)
- `post` advisory when suppressed → no published advisory.
- `post` two oversized skips → one coalesced advisory with count 2.
- `post` two access-lost for the same folderID → one permission notice; different folders → two.
- `suppress(.oversizedImageSkipped)` → raw value written via `mutate`; `suppress(.watchedFolderAccessLost)`
  → set unchanged (the guard).
- `resolve` a permission notice → cleared.

### `SettingsStoreTests.swift` (extend)
- Default `suppressedNotices == []`.
- Round-trip a set with one advisory raw value.
- A pre-feature blob (no `suppressedNotices` key) decodes to `[]` (the fallback).

### `MenuBarIconStateTests.swift` (extend)
- advisory severity → amber badge; permission → red badge; precedence vs locked/capturing/sync/update.

### Verified by review / live pass, not unit test
- The `ScreenshotWatcher` callbacks fire on a real stale bookmark and a real >10 MB screenshot.
- The popover anchors to the status item; the banner renders above the list; Grant Access… opens
  the panel and re-bookmarks; Stop watching removes the folder.

## UI-verification note

Drive via the `copynest-ui-automation` skill (with the user's go-ahead): force an oversized image
skip and confirm the amber badge + menu row + popover + banner, and that "Don't show this again"
survives relaunch; remove a watched folder's access and confirm the red badge + non-mutable
permission notice + Grant/Stop/Later. Screenshot each and read back.

## Done-criteria checklist

- [x] `NoticeKind`/`NoticeSeverity`/`UserNotice` + pure `NoticeDecision` + `NoticeCenter` land in Core, UI-free.
- [x] `suppressedNotices` persists and back-compat-decodes to `[]`.
- [x] Oversized image (capture + screenshot paths) posts a suppressible advisory; mute survives relaunch.
- [x] Stale/denied watched folder posts a non-suppressible permission notice; Grant resumes capture; Stop watching removes it; Later defers and it returns next launch.
- [x] Permission kinds cannot enter `suppressedNotices` (guard unit-tested).
- [x] Menu-bar badge precedence correct; menu rows + popover + banner render; "Show all notifications again" reset works.
- [x] No notice carries clipboard content; nothing logged with content.
- [x] `swift build` + `swift test` green.

## Risks / open questions

- **`onSkip` payload.** If `noteSkip` (`CaptureCoordinator:250-253`) doesn't carry the byte count /
  source app, extend it additively so the advisory can show "14.2 MB from Shottr". Confirm at impl time.
- **Enum shape for the badge.** Two flat cases vs one `notice(NoticeSeverity)` associated-value case,
  pick whichever keeps the `symbol`/`resolve` switches cleanest; both are fine.
- **Permission notice presentation when the panel is closed.** The badge + menu row always work; the
  popover is the primary card. Decide whether a fresh access-loss at launch also auto-opens the popover
  or just badges (recommend: badge + row only, no surprise popover on launch, mirror the What's New
  "no changelog on fresh install" restraint).
- **Coalescing window for advisories.** Per-session vs per-N-seconds. Start per-session (simplest);
  revisit if it feels stale.
