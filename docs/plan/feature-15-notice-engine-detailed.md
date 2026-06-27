# Feature 15 · Generic notice engine (actions as data): detailed implementation plan

**Track:** Feature  **Order:** 32  **Status:** Planned (in progress)  **Depends on:** none (rebuilds the ui-12 / extra-04 notice core)
**Downstream:** feature-16 (consumes the `onLog` seam), ui-18 (consumes the slices + the action data), ui-19 (renders the logged actions + lifecycle pill)
**Companion to:** `docs/plan/feature-15-notice-engine.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (`bfa5a5e`). It names the exact
files, the moved enum, the new descriptor + role + lifecycle types, the `NoticeCenter`
state machine, the three slices, the `onLog` seam, and the test order. One sentence
frames the design: **each `NoticeKind` declares its action buttons as data
(`UserNotice.actions: [NoticeActionDescriptor]`), and every live notice carries a
three-state presentation lifecycle (active / snoozed / closed) inside `NoticeCenter`
so the menu-bar badge can derive from the Active slice alone, while suppression stays a
separate, advisory-only, guarded mute.** Core stays UI-free, `NoticeAction` stays the
stable dispatch contract, and the two release-blocker invariants (a permission kind can
never enter `suppressedNotices`; a notice carries metadata only) are unchanged and
re-pinned.

## Scope boundary (read this before touching a file)

This plan is **Core + the model + the badge-source change**. It deliberately stops short
of the cross-surface rendering rework.

- **feature-15 (this plan) owns:** the moved `NoticeAction` enum, `NoticeActionRole`,
  `NoticeActionDescriptor`, `UserNotice.actions`, the three-state lifecycle in
  `NoticeCenter` (`snooze` / `dismiss` / `suppress` / `resolve`), the three slices and the
  Active-only badge in `NoticeDecision`, the `onLog` seam, and the minimum `AppDelegate` +
  `MenuBarController` rewire to keep the app building and coherent (the `$entries`
  observer, the badge fed from the Active slice, `.later`→`snooze` / `.dismiss`→close in
  the dispatch). It does **not** rewrite `NoticeActionButtons`.
- **ui-18 owns:** replacing `NoticeActionButtons`' per-kind `switch` with a loop over
  `notice.actions`, rendering the `.later` button + the ✕ chrome, truncation + tooltips,
  click→popover with no auto-dismiss, the popover inbox UI, and routing each surface to
  its slice (badge = Active, menu/banner = Listed, popover = Inbox). feature-15 lands the
  *data and the slices*; ui-18 consumes them.
- **feature-16 owns:** the `LogStore` that the `onLog` closure feeds. feature-15 only
  defines and fires the closure; it never imports the store.

When in doubt about whether a change belongs here, ask: "does a Core unit test prove it
without a live view?" If no, it is probably ui-18.

## Overview: what exists at HEAD

The ui-12 / extra-04 notice subsystem (`PROGRESS.md` entries) at HEAD:

- **Core (`CopyNestCore/Notifications/`).**
  - `UserNotice.swift`: `NoticeSeverity` (`.advisory` / `.permission`, `:9`), `NoticeKind`
    (`oversizedImageSkipped` / `clipboardCaptureFailed` / `watchedFolderAccessLost`, `:19`)
    with `severity` (`:27`) and `isSuppressible` (`:35`), `CaptureFailureReason` (`:43`),
    and `UserNotice` (`:51`) carrying `kind` + `Detail` (`:57`) + a coalescing `count`
    (`:54`). `id` (`:75`) is the dedupe identity (kind raw value, folder-scoped for the
    folder loss). `title`/`message` (`:90`/`:106`) and the factories (`:124`) are computed
    from metadata only. **There is no content field, by construction.**
  - `NoticeDecision.swift`: pure `shouldPresent(kind:suppressed:)` (`:15`) and
    `badge(for: [UserNotice])` (`:20`, permission outranks advisory).
  - `NoticeCenter.swift`: `@MainActor ObservableObject`. Published `advisory: UserNotice?`
    (`:20`, single coalescing slot) and `permissionNotices: [UserNotice]` (`:24`), derived
    `permission` (`:28`). `badgeSeverity` (`:42`) reads `liveNotices` (`:46`, **advisory +
    every permission notice**, the line that becomes Active-only). `post` (`:52`),
    `acknowledgeAdvisory` (`:83`), `suppress` (`:89`, the guarded mute), `dismiss` (`:99`,
    today the single hide path that doubles as Later and ✕), `dismissCurrent` (`:109`),
    `resolve`/`resolvePermission` (`:119`/`:125`), `disableClipboardImageCapture` (`:134`),
    `disableFolderWatching` (`:144`).
- **UI (`CopyNestUI/Notifications/UserNoticeView.swift`).** `NoticeAction` is declared
  HERE (`:12`), in the UI layer. `NoticeActionButtons` (`:43`) is the per-kind `switch`
  this plan turns into data. `NoticeDismissButton` (`:73`) is the ✕ that emits `.dismiss`.
  `UserNoticeView` (the popover card, `:86`) and `NoticeBanner` (the panel banner, `:118`)
  both render `NoticeActionButtons` + `NoticeDismissButton`.
- **Badge (`CopyNestUI/MenuBar/MenuBarIconState.swift`).** `resolve(... notice:
  NoticeSeverity? ...)` (`:26`) picks `noticeAdvisory` / `noticePermission`. The *source*
  is the conflated "current notice": `AppDelegate.refreshMenuBarCount()` passes
  `notice: noticeCenter.map { $0.permission ?? $0.advisory }` (`AppDelegate.swift:323`),
  and `MenuBarController.updateState` maps it with `notice: notice?.severity`
  (`MenuBarController.swift:197`). The same `notice` value drives the badge AND the
  popover card AND the fallback-menu row (`:94`, `:167`).
- **App (`CopyNestApp/AppDelegate.swift`).** Owns one `NoticeCenter` (`:148`). The fan-out
  observer subscribes to `$advisory.combineLatest($permissionNotices)` (`:160`) and on
  every change sets `panelVM?.notice = permissionNotices.last ?? advisory` (`:164`) and
  re-badges. `handleNoticeAction(_:)` (`:345`) is the one dispatch `switch` over
  `NoticeAction`; the `.dismiss` case calls `dismissCurrent()`.

### Why the rebuild

Two structural limits, both named in the light plan:

1. **Adding a kind means editing the view.** The button list lives in
   `NoticeActionButtons`' per-kind `switch`, so a fourth kind needs a UI edit. The fix is
   to make the action list *data* on the model (`UserNotice.actions`), so every surface
   renders any kind by looping.
2. **One presentation state for all surfaces.** Today a notice is either live (badges +
   shows everywhere) or gone. The refined req-1/req-4 want **"Later"** (stop the icon
   nagging, keep the notice in the menu and history) distinct from **✕** (remove it from
   the menu and history, keep it in the popover inbox), distinct from **suppress**
   (permanent advisory mute) and **resolve** (the condition cleared). That needs a
   per-notice lifecycle the badge can read a slice of.

## The decisions, locked

1. **`NoticeAction` moves to Core; it stays the dispatch contract.** `UserNotice.actions`
   is computed in Core, so `NoticeAction`, `NoticeActionRole`, and `NoticeActionDescriptor`
   must live in Core. `NoticeAction` moves out of `UserNoticeView.swift` into
   `CopyNestCore/Notifications/NoticeAction.swift`. It keeps its exact cases (the stable
   contract `AppDelegate.handleNoticeAction` switches on), gains a `.later` case, and
   becomes `Hashable` (so it can be a descriptor's `Identifiable.id`). The UI already
   `import CopyNestCore`, so no UI call site changes except deleting the local declaration.
2. **Actions are data, `.later` is universal, ✕ is chrome.** `UserNotice.actions:
   [NoticeActionDescriptor]` returns the ordered affirmative buttons for a notice, computed
   purely from `kind` + `detail`, with `.later` appended to **every** notice (role
   `.cancel`). The ✕ close (`.dismiss`) is NOT in `actions`; it stays the universal chrome
   button (`NoticeDismissButton`), the same shape a window close control has. So a surface
   renders `notice.actions` as the row of buttons plus one fixed ✕.
3. **The lifecycle lives in `NoticeCenter`, not on `UserNotice`.** A live notice's
   presentation state is runtime state the center owns, keyed by `notice.id`. The center
   stores one ordered array of `NoticeEntry { notice, state }` where state is
   `NoticeLifecycleState { active, snoozed, closed }`. **Resolved is not a stored state:**
   resolving removes the entry entirely (it survives only in feature-16's log). `UserNotice`
   gains no lifecycle field, so it stays a clean metadata-only value that is safe to copy,
   log, and render.
4. **The badge derives from the Active slice only.** `NoticeDecision` computes the slices
   and the badge from the entries; the badge reads Active entries alone, so a snoozed or
   closed notice no longer lights the menu-bar icon. `MenuBarController.updateState` gains a
   distinct `badgeSeverity` input (Active-only) separate from the `notice` it shows in the
   card/menu, which is the concrete "badge-source change".
5. **`onLog` is an injected closure carrying metadata only.** `NoticeCenter` exposes
   `var onLog: ((NoticeLogEvent) -> Void)?` that fires on post and on every transition and
   dispatched action. `NoticeLogEvent` carries a (metadata-only) `UserNotice` + a
   `NoticeTransition`; it never carries content. feature-16 wires
   `noticeCenter.onLog = logStore.append` without `NoticeCenter` importing the store.
6. **The two invariants are unchanged and re-pinned.** Only `suppress` writes
   `suppressedNotices`, only for `isSuppressible` kinds; `snooze`, `dismiss`, and `resolve`
   never write it. `UserNotice` has no content field, and `NoticeLogEvent` inherits that.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Notifications/NoticeAction.swift` **(new)** | Move `NoticeAction` here from the UI (add `.later`, make it `Hashable`). Add `NoticeActionRole` and `NoticeActionDescriptor`. No SwiftUI. |
| `Sources/CopyNestCore/Notifications/UserNotice.swift` | Add `var actions: [NoticeActionDescriptor]` computed from `kind` + `detail`. No other change (the no-content shape is untouched). |
| `Sources/CopyNestCore/Notifications/NoticeLifecycle.swift` **(new)** | `NoticeLifecycleState`, `NoticeEntry`, `NoticeTransition`, `NoticeLogEvent`. |
| `Sources/CopyNestCore/Notifications/NoticeDecision.swift` | Rework over `[NoticeEntry]`: `active` / `listed` / `inbox` slice functions, `badge(for entries:)` (Active-only), keep a `badge(forActive:)` precedence helper. `shouldPresent` unchanged. |
| `Sources/CopyNestCore/Notifications/NoticeCenter.swift` | Replace `advisory` / `permissionNotices` with one `@Published private(set) var entries: [NoticeEntry]`; add `snooze` / `dismiss`(now ✕→closed) / `resolve` (remove) and keep `suppress`; the slice accessors (`badgeSeverity`, `badgeNotice`, `listed`, `inbox`, `primaryListedNotice`); the `onLog` seam; re-trigger re-arm in `post`; adapt the cross-cutting actions. |
| `Sources/CopyNestUI/Notifications/UserNoticeView.swift` | Delete the local `NoticeAction` declaration (it now comes from Core). **No other change in this plan** (the data-driven button loop is ui-18). |
| `Sources/CopyNestUI/MenuBar/MenuBarController.swift` | `updateState` gains `badgeSeverity: NoticeSeverity?`, fed to `MenuBarIconState.resolve(notice:)`; the existing `notice: UserNotice?` stays for the card + fallback row. |
| `Sources/CopyNestApp/AppDelegate.swift` | Fan-out observer moves to `$entries`; feed `panelVM?.notice = noticeCenter.primaryListedNotice` and the badge from `noticeCenter.badgeSeverity`; `handleNoticeAction` routes `.later`→`snooze`, `.dismiss`→close; wire `onLog` to a no-op stub (feature-16 replaces it). |
| `Tests/CopyNestCoreTests/NoticeActionsTests.swift` **(new)** | The actions-as-data contract (per-kind tables + the universal `.later` + the "no view needed" proof). |
| `Tests/CopyNestCoreTests/NoticeCenterTests.swift` | Migrate to the entries model; add the lifecycle, slice, re-trigger, and `onLog` cases; keep the suppress-guard release-blocker test green. |
| `Tests/CopyNestCoreTests/NoticeDecisionTests.swift` | Migrate `badge` to the Active-slice form; add the slice-partition cases. |
| `Tests/CopyNestUITests/MenuBarIconStateTests.swift` | Confirm the badge reads the Active-only severity input (no resolve() logic change; the source change is asserted at the center/decision level). |

`MenuBarIconState.swift`, `NoticeBanner`, `UserNoticeView`'s body, and the panel banner
view are untouched here on purpose: the badge state machine takes a `NoticeSeverity?` and
does not care where it came from, and the per-surface rendering split is ui-18.

## 1. Exact type changes

### `NoticeAction.swift` (new, Core)

```swift
import Foundation

/// A user choice on a notice, dispatched by AppDelegate.handleNoticeAction. THE stable
/// dispatch contract: surfaces emit a case, the app maps it to a NoticeCenter transition
/// or a folder/settings action. Moved here from the UI so UserNotice.actions can be
/// computed in Core; UI references it via `import CopyNestCore`. Hashable so it can be a
/// NoticeActionDescriptor's Identifiable id.
public enum NoticeAction: Sendable, Hashable {
    case raiseLimit            // open Settings ▸ Capture to raise the image size cap
    case disableCapture        // turn off clipboard image/screenshot capture
    case suppressAdvisory      // "Don't show again" (advisory only -> suppress)
    case later                 // NEW: "Later" -> snooze (badge clears, stays listed)
    case dismiss               // the ✕ close -> dismiss (removed from listed, kept in inbox)
    case grantFolderAccess     // re-grant a watched folder
    case stopWatchingFolder    // remove this one watched folder
    case disableFolderWatching // turn off the whole screenshot folder-watch feature
}

/// How a surface should style an action button. Pure data; the UI (ui-18) maps each role
/// to a SwiftUI button style. No styling lives in Core.
public enum NoticeActionRole: Sendable, Equatable {
    case primary       // the recommended/affirmative action (default-button styling)
    case standard      // a normal secondary action
    case destructive   // heavier, visually distinct (Don't show again, Turn off watching)
    case cancel        // de-emphasized (Later)
}

/// One action button declared as data. Holds the dispatch id + a metadata-only title +
/// a style role. NEVER a closure, so Core keeps not importing AppKit: the id is what the
/// surface dispatches through handleNoticeAction.
public struct NoticeActionDescriptor: Sendable, Identifiable, Equatable {
    public let id: NoticeAction        // both the SwiftUI identity and the dispatch token
    public let title: String           // built from kind + detail metadata only
    public let role: NoticeActionRole

    public init(id: NoticeAction, title: String, role: NoticeActionRole) {
        self.id = id
        self.title = title
        self.role = role
    }
}
```

### `UserNotice.actions` (added to `UserNotice.swift`)

```swift
/// The ordered affirmative buttons for this notice, as data, computed from kind + detail.
/// `.later` (snooze) is appended to EVERY notice. The ✕ close (`.dismiss`) is NOT here: it
/// is universal chrome the surface renders separately. Titles are metadata only (the folder
/// display name, never content). This is the data that replaces NoticeActionButtons' switch;
/// adding a NoticeKind needs only an entry here, no view edit (ui-18 just loops over it).
public var actions: [NoticeActionDescriptor] {
    var list: [NoticeActionDescriptor]
    switch detail {
    case .oversizedImage:
        list = [
            .init(id: .raiseLimit, title: "Raise limit", role: .primary),
            .init(id: .disableCapture, title: "Disable capture", role: .standard),
            .init(id: .suppressAdvisory, title: "Don't show again", role: .destructive),
        ]
    case .captureFailed(let reason, _):
        switch reason {
        case .unreadable:
            // "Disable capture" is the only remedy for an unreadable image -> primary.
            list = [.init(id: .disableCapture, title: "Disable capture", role: .primary)]
        case .storeWrite:
            // A store-write failure (disk full / crypto) has no image-only remedy:
            // Later + the ✕ chrome are the only moves. No functional action.
            list = []
        }
    case .watchedFolderAccessLost(_, let folderDisplayName):
        list = [
            .init(id: .grantFolderAccess, title: "Grant Access…", role: .primary),
            // The folder display name is interpolated from detail metadata (never content).
            .init(id: .stopWatchingFolder, title: "Stop watching \(folderDisplayName)", role: .standard),
            .init(id: .disableFolderWatching, title: "Turn off folder watching", role: .destructive),
        ]
    }
    list.append(.init(id: .later, title: "Later", role: .cancel))
    return list
}
```

**Per-kind action table (what the data resolves to):**

| Kind / detail | actions (in order) | roles | ✕ chrome |
|---|---|---|---|
| `oversizedImageSkipped` (advisory) | Raise limit · Disable capture · Don't show again · Later | primary · standard · destructive · cancel | yes |
| `clipboardCaptureFailed` `.unreadable` (permission) | Disable capture · Later | primary · cancel | yes |
| `clipboardCaptureFailed` `.storeWrite` (permission) | Later | cancel | yes |
| `watchedFolderAccessLost` (permission) | Grant Access… · Stop watching FOLDER · Turn off folder watching · Later | primary · standard · destructive · cancel | yes |

This is a verbatim, behavior-preserving move of what `NoticeActionButtons` (`:43-67`)
renders today, plus the universal `.later`. The one copy change is "Stop watching" gaining
the folder name (the light plan's "Stop watching FOLDER"); the raise-limit cap already
lives in the message body, so its button stays static.

### Lifecycle types (`NoticeLifecycle.swift`, new, Core)

```swift
import Foundation

/// The presentation state of a LIVE notice. Resolved is not here: resolving removes the
/// entry entirely (it survives only in the log), so a live entry is always one of these.
public enum NoticeLifecycleState: Sendable, Equatable {
    case active     // just posted or just re-triggered: the badge flags it; listed; in inbox
    case snoozed    // "Later": no badge; STILL listed (menu + history); in inbox
    case closed     // ✕: no badge; NOT listed; STILL in inbox this session
}

/// A live notice plus its presentation state. NoticeCenter stores one ordered array of
/// these, deduped by `notice.id`. Equatable + Sendable so slices publish cleanly and
/// NoticeDecision stays pure.
public struct NoticeEntry: Sendable, Equatable, Identifiable {
    public var notice: UserNotice
    public var state: NoticeLifecycleState
    public var id: String { notice.id }

    public init(notice: UserNotice, state: NoticeLifecycleState = .active) {
        self.notice = notice
        self.state = state
    }
}

/// What just happened to a notice. The onLog / feature-16 vocabulary. `posted` is a first
/// appearance; `reTriggered` is a re-post that re-armed a snoozed/closed entry to active;
/// `action` carries the dispatched functional action token.
public enum NoticeTransition: Sendable, Equatable {
    case posted
    case reTriggered
    case opened          // click -> popover (ui-18 wires the click; no state change)
    case snoozed
    case closed          // ✕
    case suppressed
    case resolved
    case action(NoticeAction)
}

/// One metadata-only log event emitted by NoticeCenter.onLog. Carries a UserNotice (which
/// is metadata only BY CONSTRUCTION: no content field) + the transition. feature-16 maps it
/// to a LogEntry. Never carries clipboard content.
public struct NoticeLogEvent: Sendable, Equatable {
    public let notice: UserNotice
    public let transition: NoticeTransition

    public init(notice: UserNotice, transition: NoticeTransition) {
        self.notice = notice
        self.transition = transition
    }
}
```

## 2. `NoticeCenter` transitions

The center collapses the old `advisory` slot + `permissionNotices` array into one ordered,
id-deduped store, and adds the lifecycle:

```swift
@MainActor
public final class NoticeCenter: ObservableObject {
    /// The single live store: every active/snoozed/closed notice, ordered by first post,
    /// deduped by `notice.id`. Replaces `advisory` + `permissionNotices`. Surfaces derive
    /// their slices from this via NoticeDecision.
    @Published public private(set) var entries: [NoticeEntry] = []

    /// feature-16 seam: fires on post and on every transition/action, metadata only.
    /// nil = nothing recorded. NoticeCenter never imports the log store.
    public var onLog: ((NoticeLogEvent) -> Void)?

    private let settings: () -> AppSettings
    private let mutate: (@escaping (inout AppSettings) -> Void) -> Void
    // init unchanged (settings getter + mutate setter)
}
```

### Slice accessors (delegate to `NoticeDecision`)

```swift
/// Badge severity for the menu bar: Active entries only, permission outranks advisory,
/// nil if no Active notice. THE badge-source change: a snoozed/closed notice is excluded.
public var badgeSeverity: NoticeSeverity? { NoticeDecision.badge(for: entries) }

/// The Active notice that drives the badge (permission-first), or nil. For the surfaces
/// that show one glyph/notice.
public var badgeNotice: UserNotice? { NoticeDecision.badgeNotice(for: entries) }

/// Active ∪ Snoozed: the menu row + history banner slice.
public var listed: [UserNotice] { NoticeDecision.listed(entries) }

/// Active ∪ Snoozed ∪ Closed-this-session: the popover inbox slice (entries, so ui-18
/// can style snoozed/closed differently).
public var inbox: [NoticeEntry] { NoticeDecision.inbox(entries) }

/// The interim single "current notice" for the banner/popover until ui-18 renders the
/// whole inbox: the precedence winner (permission-first) over the Listed slice. ui-18
/// supersedes this with full-slice rendering.
public var primaryListedNotice: UserNotice? { NoticeDecision.badgeNotice(forListed: entries) }
```

### `post(_:)` (with re-trigger re-arm)

```swift
public func post(_ notice: UserNotice) {
    // Advisory suppression first: a muted advisory never becomes an entry and is not logged
    // (nothing fired). Permission kinds are never suppressible, so this is a no-op for them.
    guard NoticeDecision.shouldPresent(kind: notice.kind, suppressed: settings().suppressedNotices) else {
        return
    }
    if let idx = entries.firstIndex(where: { $0.id == notice.id }) {
        let wasInactive = entries[idx].state != .active
        // Advisory coalesces its count across the repeat (and across a re-arm); permission
        // replaces in place (keeps the latest metadata).
        let merged: UserNotice
        if notice.kind == .oversizedImageSkipped {
            merged = UserNotice(kind: notice.kind, detail: notice.detail,
                                count: entries[idx].notice.count + notice.count)
        } else {
            merged = notice
        }
        entries[idx].notice = merged
        entries[idx].state = .active                 // re-arm: snoozed/closed -> active
        emit(merged, wasInactive ? .reTriggered : .posted)
    } else {
        let entry = NoticeEntry(notice: notice, state: .active)
        entries.append(entry)
        emit(notice, .posted)
    }
}
```

The **re-trigger rule** is the `state = .active` line: a re-`post` of the same id always
re-arms a Snoozed or Closed entry back to Active (badge returns, Closed re-joins Listed),
and logs `.reTriggered`. A repeat while already Active logs `.posted` (and bumps an
advisory count).

### The four transitions

```swift
/// "Later": stop the icon nagging, keep the notice in the menu and history. Sets state to
/// snoozed. Does NOT remove the entry. Does NOT write suppressedNotices.
public func snooze(_ notice: UserNotice) {
    transition(notice.id, to: .snoozed, log: .snoozed)
}

/// ✕ close: remove from the menu and history; keep in the popover inbox this session. Sets
/// state to closed. Does NOT remove the entry. Does NOT write suppressedNotices. (This is
/// the new meaning of `dismiss`; the old hide-and-re-post combined-path is gone.)
public func dismiss(_ notice: UserNotice) {
    transition(notice.id, to: .closed, log: .closed)
}

/// "Don't show again": the advisory-only permanent mute. THE ONLY transition that writes
/// suppressedNotices, and only for an isSuppressible kind (release-blocker guard). Removes
/// every entry of that kind (a muted kind must not linger).
public func suppress(_ kind: NoticeKind) {
    guard kind.isSuppressible else { return }   // permission kind -> no write, no log
    mutate { $0.suppressedNotices.insert(kind.rawValue) }
    let removed = entries.filter { $0.notice.kind == kind }
    entries.removeAll { $0.notice.kind == kind }
    removed.forEach { emit($0.notice, .suppressed) }
}

/// The condition cleared (folder readable again, grant succeeded, capture disabled): remove
/// the entry from EVERY slice. It survives only in the log. Never writes suppressedNotices.
public func resolve(_ notice: UserNotice) { resolvePermission(id: notice.id) }

public func resolvePermission(id: String) {
    guard let entry = entries.first(where: { $0.id == id }) else { return }
    entries.removeAll { $0.id == id }
    emit(entry.notice, .resolved)
}

private func transition(_ id: String, to state: NoticeLifecycleState, log: NoticeTransition) {
    guard let idx = entries.firstIndex(where: { $0.id == id }) else { return }
    entries[idx].state = state
    emit(entries[idx].notice, log)
}

private func emit(_ notice: UserNotice, _ transition: NoticeTransition) {
    onLog?(NoticeLogEvent(notice: notice, transition: transition))
}
```

**What each transition does and must NOT do:**

| Transition | State change | Writes `suppressedNotices`? | Removes entry? | onLog |
|---|---|---|---|---|
| `post` (new) | insert → active | no | no | `.posted` |
| `post` (re-arm) | snoozed/closed → active | no | no | `.reTriggered` |
| `snooze` | → snoozed | **no** (must not) | **no** (stays listed) | `.snoozed` |
| `dismiss` (✕) | → closed | **no** (must not) | **no** (stays in inbox) | `.closed` |
| `suppress` | n/a | **yes** (advisory only) | yes (all of that kind) | `.suppressed` |
| `resolve` | n/a | no | yes (every slice) | `.resolved` |

`acknowledgeAdvisory` and `dismissCurrent` (the ui-12 helpers) are removed: the ✕ now maps
to `dismiss(_:)` of a specific notice, and "Later" to `snooze(_:)`. `AppDelegate` resolves
"which notice is on screen" via `primaryListedNotice` before calling the transition (it
already does this kind of lookup in `currentFolderNotice()`).

### The cross-cutting actions (adapted)

`disableClipboardImageCapture` and `disableFolderWatching` keep their settings flips but now
operate on `entries` and emit an `.action` event for the dispatched action:

```swift
public func disableClipboardImageCapture() {
    mutate { $0.captureClipboardImages = false }
    removeAndLog(where: { $0.kind == .oversizedImageSkipped || $0.kind == .clipboardCaptureFailed },
                 as: .action(.disableCapture))
}

public func disableFolderWatching() {
    mutate { $0.screenshotAutoCaptureEnabled = false }
    removeAndLog(where: { $0.kind == .watchedFolderAccessLost }, as: .action(.disableFolderWatching))
}
```

(`removeAndLog` filters, removes, and emits the given transition per removed notice.) The
functional folder actions handled in `AppDelegate` (`grantWatchedFolderAccess`,
`stopWatchingFolderFromNotice`) still call `resolve(_:)` at the end; they additionally emit
`.action(.grantFolderAccess)` / `.action(.stopWatchingFolder)` via the center so the log has
the full trail (a tiny `noteAction(_:on:)` helper on the center, or AppDelegate emits before
resolving). Specify: AppDelegate routes every functional action through a center call that
logs, so feature-16 gets one entry per dispatched action without AppDelegate knowing the
store.

## 3. `NoticeDecision` (pure, over entries)

The decider stays pure; it just learns the slices and the Active-only badge so everything
unit-tests without a live center or view:

```swift
public enum NoticeDecision {
    /// Unchanged: a suppressible kind shows only when un-muted; a permission kind always.
    public static func shouldPresent(kind: NoticeKind, suppressed: Set<String>) -> Bool {
        kind.isSuppressible ? !suppressed.contains(kind.rawValue) : true
    }

    // MARK: Slices

    public static func active(_ entries: [NoticeEntry]) -> [UserNotice] {
        entries.filter { $0.state == .active }.map(\.notice)
    }
    public static func listed(_ entries: [NoticeEntry]) -> [UserNotice] {
        entries.filter { $0.state == .active || $0.state == .snoozed }.map(\.notice)
    }
    public static func inbox(_ entries: [NoticeEntry]) -> [NoticeEntry] {
        entries   // active ∪ snoozed ∪ closed are exactly the live store
    }

    // MARK: Badge (Active only)

    /// The badge severity: ACTIVE entries only, permission outranks advisory, nil if none.
    public static func badge(for entries: [NoticeEntry]) -> NoticeSeverity? {
        badge(forActive: active(entries))
    }
    /// The precedence-only helper (what the old badge(for:) did), retained so the existing
    /// precedence test has a direct target and the Active filtering is a separate concern.
    public static func badge(forActive notices: [UserNotice]) -> NoticeSeverity? {
        if notices.contains(where: { $0.severity == .permission }) { return .permission }
        if notices.contains(where: { $0.severity == .advisory }) { return .advisory }
        return nil
    }

    /// The single Active notice that wins the badge (permission-first, latest), or nil.
    public static func badgeNotice(for entries: [NoticeEntry]) -> UserNotice? {
        precedenceWinner(active(entries))
    }
    /// The single Listed notice the interim banner/card shows (permission-first, latest).
    public static func badgeNotice(forListed entries: [NoticeEntry]) -> UserNotice? {
        precedenceWinner(listed(entries))
    }
    private static func precedenceWinner(_ notices: [UserNotice]) -> UserNotice? {
        notices.last(where: { $0.severity == .permission }) ?? notices.last
    }
}
```

Everything the surfaces read (badge, listed, inbox) is now a pure function of the entries +
their states, so the lifecycle and the slicing are fully unit-testable.

## 4. The `onLog` seam (for feature-16)

- **Where:** `NoticeCenter.onLog: ((NoticeLogEvent) -> Void)?`, set by the app after
  construction.
- **What fires it:** `post` (`.posted` / `.reTriggered`), `snooze` (`.snoozed`),
  `dismiss` (`.closed`), `suppress` (`.suppressed`, one per removed entry of the kind),
  `resolve`/`resolvePermission` (`.resolved`), the cross-cutting + functional actions
  (`.action(...)`), and a future `noteOpened` (`.opened`, when ui-18 wires the click).
- **Payload:** `NoticeLogEvent { notice: UserNotice, transition: NoticeTransition }`. The
  `notice` is metadata only by construction (kind, detail's folder name / cap bytes /
  source app name, title, id); no content can be present. The transition carries the action
  token for `.action(...)`.
- **The wiring feature-16 does:** `noticeCenter.onLog = logStore.append`, where
  feature-16 adds `func append(_ event: NoticeLogEvent)` to `LogStore` that maps the event
  to a `LogEntry` (kind = `event.notice.kind`, action = the token inside
  `event.transition`, message built from the kind + transition + detail metadata). Because
  the closure takes a Notifications-owned value type, `NoticeCenter` never imports
  `LogStore`, and `LogStore` never imports the center.
- **Data per transition:** see the table in §2. One event per call, in dispatch order, so
  feature-16 reconstructs the exact sequence (post → snooze → re-trigger → close →
  re-trigger → resolve, etc.).

feature-15 ships `onLog` wired to a no-op (or a tiny `os.Logger` line, content-free) so the
seam is exercised and tested; feature-16 swaps in the store.

## 5. Test plan (TDD order, security first)

XCTest, the existing `NoticeCenterTests` `SettingsBox` harness (`:13`) and a small `onLog`
spy. Write the failing tests in this order; security first.

### Security (release blockers) — write first

| # | Test | File | Pins |
|---|---|---|---|
| 1 | `testSuppressWritesOnlyForSuppressibleKinds` (keep) | `NoticeCenterTests` | suppress(advisory) writes the raw value; suppress(`watchedFolderAccessLost`) and suppress(`clipboardCaptureFailed`) leave `suppressedNotices` unchanged. RELEASE BLOCKER. |
| 2 | `testSnoozeAndDismissNeverWriteSuppressedNotices` (new) | `NoticeCenterTests` | post an advisory + a permission notice; `snooze` both, `dismiss` both; `suppressedNotices` stays empty after all four. Snooze/dismiss are dismissal, not mute. RELEASE BLOCKER companion. |
| 3 | `testResolveNeverWritesSuppressedNotices` (new) | `NoticeCenterTests` | resolve a permission notice; `suppressedNotices` unchanged. |
| 4 | `testNoticeLogEventCarriesMetadataOnly` (new) | `NoticeCenterTests` | wire the spy; post a folder-loss + an oversize; assert each event's `notice` exposes only kind/detail/title/id and that `UserNotice` has no content-bearing field (compile-time: there is none; runtime: the title/message are the metadata strings). Guards the no-content invariant across the new event type. |
| 5 | `testActionDescriptorTitlesAreMetadataOnly` (new) | `NoticeActionsTests` | the `stopWatchingFolder` title is exactly `"Stop watching \(displayName)"` for a given folder name; no other title interpolates anything but the folder name; none can carry content. |

### Actions as data

| # | Test | File | Pins |
|---|---|---|---|
| 6 | `testOversizedActionsAreData` | `NoticeActionsTests` | `oversizedImage(...).actions` == `[raiseLimit(.primary), disableCapture(.standard), suppressAdvisory(.destructive), later(.cancel)]` (ids + roles + titles). |
| 7 | `testUnreadableFailureActionsAreData` | `NoticeActionsTests` | `.unreadable` → `[disableCapture(.primary), later(.cancel)]`. |
| 8 | `testStoreWriteFailureActionsAreLaterOnly` | `NoticeActionsTests` | `.storeWrite` → `[later(.cancel)]` (no functional remedy). |
| 9 | `testFolderLossActionsAreData` | `NoticeActionsTests` | `[grantFolderAccess(.primary), stopWatchingFolder(.standard), disableFolderWatching(.destructive), later(.cancel)]`. |
| 10 | `testEveryKindEndsWithLaterAndIsNonEmpty` | `NoticeActionsTests` | iterate `NoticeKind.allCases`, build a representative notice each, assert `actions` is non-empty and `actions.last?.id == .later`. **The "a new kind surfaces its actions with no UI-switch edit" proof:** the assertion runs entirely on the Core model, no view; a future kind that forgets its `actions` entry fails here, not in a view. |

### Lifecycle + slices

| # | Test | File | Pins |
|---|---|---|---|
| 11 | `testSnoozeClearsBadgeButStaysListed` | `NoticeCenterTests` | post a permission notice (`badgeSeverity == .permission`, in `listed`); `snooze` it; `badgeSeverity == nil`, still in `listed`, still in `inbox`. |
| 12 | `testDismissRemovesFromListedButStaysInInbox` | `NoticeCenterTests` | post; `dismiss` (✕); not in `listed`, `badgeSeverity == nil`, STILL in `inbox`. |
| 13 | `testRePostReArmsSnoozedToActive` | `NoticeCenterTests` | post → snooze (badge nil) → post same id; `badgeSeverity` back, state active, in `listed`. |
| 14 | `testRePostReArmsClosedToActive` | `NoticeCenterTests` | post → dismiss → post same id; back in `listed`, badge restored. |
| 15 | `testResolveRemovesFromEverySlice` | `NoticeCenterTests` | post → resolve; absent from `active`/`listed`/`inbox`, `badgeSeverity == nil`. |
| 16 | `testAdvisoryCoalesceCountSurvivesReArm` | `NoticeCenterTests` | post oversize ×2 (count 2) → snooze → post again; count 3, active. |
| 17 | `testPerFolderDedupeUnderEntries` (migrate) | `NoticeCenterTests` | two folders → two entries; same folder twice → one; resolving one leaves the other. |
| 18 | `testBadgeIsActiveSliceOnly` | `NoticeDecisionTests` | entries = {active advisory, snoozed permission} → `badge == .advisory` (the snoozed permission does not win); {closed permission} → nil; {active permission, snoozed advisory} → `.permission`. |
| 19 | `testSlicesPartitionByState` | `NoticeDecisionTests` | a mixed entries array → `active`/`listed`/`inbox` contain exactly the expected ids. |
| 20 | `testBadgePrecedenceHelper` (migrate from `testBadgePrecedence`) | `NoticeDecisionTests` | `badge(forActive:)` keeps permission-over-advisory precedence (the retargeted old test). |
| 21 | `testNoticeKindRawValuesAreStable` (keep) | `NoticeDecisionTests` | the raw-value order is unchanged (muted-set back-compat). |

### The `onLog` seam

| # | Test | File | Pins |
|---|---|---|---|
| 22 | `testOnLogEmitsOnePerTransitionInOrder` | `NoticeCenterTests` | spy; post → snooze → post(re-arm) → dismiss → post(re-arm) → resolve; assert the exact transition sequence `[.posted, .snoozed, .reTriggered, .closed, .reTriggered, .resolved]`, one per call. |
| 23 | `testSuppressEmitsSuppressedOncePerRemovedEntry` | `NoticeCenterTests` | post oversize; `suppress(.oversizedImageSkipped)` → one `.suppressed` event, entry gone, raw value written. |
| 24 | `testRejectedSuppressEmitsNothing` | `NoticeCenterTests` | `suppress(.watchedFolderAccessLost)` with the spy → zero events, set unchanged (the guard). |
| 25 | `testCrossCuttingActionsEmitActionEvents` | `NoticeCenterTests` | `disableClipboardImageCapture()` after posting oversize + capture-failed → `.action(.disableCapture)` per removed entry, both cleared, `captureClipboardImages == false`. |
| 26 | `testSuppressedAdvisoryPostEmitsNothing` | `NoticeCenterTests` | with the kind already muted, `post` an oversize → no entry, no event (nothing fired). |

### Badge source (UI layer)

| # | Test | File | Pins |
|---|---|---|---|
| 27 | `testIconStateReadsActiveSeverity` | `MenuBarIconStateTests` | `resolve(notice: .advisory)` → `.noticeAdvisory`, `resolve(notice: .permission)` → `.noticePermission`, `resolve(notice: nil)` → no notice badge (unchanged logic; the source being Active-only is proven by tests 11/12/18). |

Migrate the existing `NoticeCenterTests` cases (`testTwoOversizedSkipsCoalesceWithCount`,
`testPermissionDedupesPerFolder`, `testResolveClearsPermission`,
`testDisableClipboardImageCaptureFlipsSettingAndClearsNotices`,
`testDisableFolderWatchingFlipsSettingAndClearsFolderNotices`) to assert against `entries` /
the slices instead of `advisory`/`permission`. Suite baseline is **564** (`PROGRESS.md`,
HEAD); this nets roughly +18 to +22 Core cases after the migrations, so expect about
**~585**; green is the bar.

### Verified by review / handed to the user (not unit)

The data-driven button rendering, the click→popover, truncation, and the inbox UI are ui-18,
not tested here. The badge appearing/clearing live as a notice is snoozed/closed/re-posted is
a ui-18 live check; feature-15 proves the slice logic headlessly.

## 6. Migration / back-compat notes

- **`NoticeAction` relocation.** It moves from `CopyNestUI/Notifications/UserNoticeView.swift`
  (`:12`) to `CopyNestCore/Notifications/NoticeAction.swift`. The cases are unchanged plus
  `.later`; it gains `Hashable`. Every existing reference (`UserNoticeView`, `NoticeBanner`,
  `MenuBarController.onNoticeAction`, `HistoryPanelViewModel.onNoticeAction`,
  `AppDelegate.handleNoticeAction`) resolves it through `import CopyNestCore` with no code
  change. `AppDelegate.handleNoticeAction` stays the one dispatch `switch` and **remains the
  stable contract**; it gains a `.later` case (→ `snooze`) and its `.dismiss` case changes
  meaning (→ close, `dismiss(_:)`).
- **Old `NoticeCenter.dismiss` was the single hide-and-re-post path for both Later and ✕.**
  Callers must split:
  - The ✕ button (`NoticeDismissButton` → `.dismiss`) now means **close**:
    `dismiss(notice)` sets state `.closed` (stays in the inbox, re-triggers on the next
    post). This is the new `dismiss(_:)` semantics.
  - "Later" is the new `.later` action → `snooze(notice)` (state `.snoozed`, stays listed).
    ui-18 adds the actual Later button; until then there is no `.later` emitter, so the
    interim behavior is: ✕ = close, no snooze surface yet. Acceptable, since the inbox UI
    that would show a closed notice is also ui-18; the Core semantics and tests land now.
  - `acknowledgeAdvisory()` and `dismissCurrent()` are deleted. The app picks the target
    notice (`primaryListedNotice`, or the folder lookup it already does) and calls the
    specific transition.
- **Published API change.** `advisory` / `permissionNotices` / `permission` are gone,
  replaced by `entries` + the slice accessors. `AppDelegate.noticeObserver` moves from
  `$advisory.combineLatest($permissionNotices)` (`:160`) to `$entries`; it sets
  `panelVM?.notice = noticeCenter.primaryListedNotice` (so a snoozed notice still banners,
  no badge) and re-badges from `noticeCenter.badgeSeverity`. The deeper "each surface
  consumes its own slice" rewrite is ui-18.
- **`NoticeDecision.badge(for: [UserNotice])` signature change.** It becomes
  `badge(for: [NoticeEntry])` (Active-filtered) with a retained `badge(forActive:)`
  precedence helper. The old `testBadgePrecedence` retargets to `badge(forActive:)`.
- **`MenuBarController.updateState` gains `badgeSeverity: NoticeSeverity?`** fed to
  `MenuBarIconState.resolve(notice:)`; the existing `notice: UserNotice?` stays for the
  card + fallback-menu row. This is the concrete "badge moves to Active-slice-only": the
  badge input is now separate from the surfaced-notice input.
- **No data migration.** `entries` is in-memory (notices are session-transient). The only
  persisted notice state is `suppressedNotices` (raw strings), unchanged; the
  raw-value-stability test stays.

## 7. Done-when (concrete, checkable)

- [ ] **A new kind needs only `actions` data, no UI-switch edit.** `UserNotice.actions`
      computes the button list from `kind` + `detail`; the existing 3 kinds render from
      data. *Verify:* tests 6-10 (esp. 10, which proves it on the Core model with no view).
- [ ] **`snooze`, `dismiss`, `suppress`, `resolve` are four distinct transitions.** Snoozed
      drops the badge but stays Listed; Closed leaves Listed but stays in Inbox; both
      re-activate on a re-post; Resolved leaves every slice. *Verify:* tests 11-15.
- [ ] **The badge derives from the Active slice only.** A snoozed/closed notice produces no
      menu-bar badge; a re-trigger restores it. *Verify:* tests 11-14, 18; the
      `MenuBarController` badge input is `badgeSeverity` (Active-only).
- [ ] **The suppress guard still rejects permission kinds; no content field; snooze/dismiss
      never mute.** *Verify:* tests 1-4, 24 (release blockers stay green).
- [ ] **`onLog` emits one metadata-only event per transition/action.** *Verify:* tests
      22-26; the seam is `noticeCenter.onLog = logStore.append`-ready (feature-16).
- [ ] **`NoticeAction` is still the dispatch contract** `AppDelegate.handleNoticeAction`
      switches on; it just moved to Core and gained `.later`. *Verify:* the app builds, the
      dispatch `switch` is exhaustive over the moved enum.
- [ ] **Scope held:** `NoticeActionButtons`' switch is untouched (ui-18), no `LogStore`
      import in `NoticeCenter` (feature-16). *Verify:* code review of the diff.
- [ ] **`swift build` and `swift test` green (~585).**

## Security invariants (stated explicitly)

- **Only `suppress` writes `suppressedNotices`, only for `isSuppressible` kinds.** `snooze`,
  `dismiss`, and `resolve` are per-occurrence dismissal, never a mute; a permission kind can
  never be silenced. Release blocker; pinned by tests 1-4, 24.
- **`UserNotice` carries metadata only, and `NoticeLogEvent` inherits it.** No content field
  exists on either; titles/messages and the event are built from kind + detail metadata
  (folder name, cap bytes, source app name). Release blocker; pinned by tests 4-5.
- **Core stays UI-free.** `NoticeAction` / `NoticeActionRole` / `NoticeActionDescriptor` and
  the lifecycle types are Foundation-only; descriptors hold a dispatch id + a string + a
  role, never a closure or an AppKit type. `NoticeCenter` never imports `LogStore`.
- **The badge cannot be lit by a dismissed notice.** It reads the Active slice alone, so a
  snoozed/closed notice is silent on the icon until its trigger re-fires.

---
*Generated: 2026-06-27*
*Based: docs/plan/feature-15-notice-engine.md, docs/plan/ui-12-user-notifications-detailed.md, docs/plan/feature-16-notice-log-store.md, docs/plan/ui-18-notice-rendering.md, docs/plan/PROGRESS.md (ui-12 + extra-04 entries, the notice-rebuild section), CLAUDE.md §6, source at HEAD bfa5a5e: Sources/CopyNestCore/Notifications/{UserNotice,NoticeDecision,NoticeCenter}.swift, Sources/CopyNestUI/Notifications/UserNoticeView.swift, Sources/CopyNestUI/MenuBar/{MenuBarIconState,MenuBarController}.swift, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestCoreTests/{NoticeCenterTests,NoticeDecisionTests,UserNoticeTests}.swift, Tests/CopyNestUITests/MenuBarIconStateTests.swift*
*Prompt: Expand the feature-15 light plan into an implementation-ready plan: NoticeActionDescriptor + NoticeActionRole + the moved/.later-extended NoticeAction, UserNotice.actions as data, the active/snoozed/closed lifecycle in NoticeCenter with snooze/dismiss/suppress/resolve transitions, the three slices + Active-only badge in NoticeDecision, the onLog seam for feature-16, the TDD test order (security first), and the migration/back-compat + scope boundary vs ui-18/feature-16.*
