# UI 19 · Settings ▸ Logs section: detailed implementation plan

**Track:** UI  **Order:** 19  **Status:** Planned  **Depends on:** feature-16 (the `LogStore` + `LogEntry` it renders, shipped), ui-18 (the `NoticeActionButtons` loop + role→style map it reuses, shipped), ui-09 (the `SettingsSection` sidebar nav it extends, shipped)
**Companion to:** `docs/plan/ui-19-settings-logs.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (e3a5a0a). ui-19 is the **read surface** for
feature-16: a new **Logs** section in Settings that renders the metadata-only `app_log` table as
a newest-first **Timeline** (`ux-design.html` §16). It builds NO store and changes NO engine: it
reads `LogStore.recent`, calls `LogStore.clear`/`export`, reuses ui-18's data-driven action loop,
and correlates logged notice rows with the live `NoticeCenter` so an Active/Snoozed notice stays
actionable from the log. Every byte on screen and in the export is metadata; no clipboard content
is ever decrypted, shown, or written.

One sentence frames it: **a `LogsViewModel` (the headless seam) loads `[LogEntry]` newest-first,
filters it client-side, and groups the `.notice` rows into per-notice threads; the `LogsTab`
renders app rows as one line and notice threads as an inline, still-interactive card that reuses
ui-18's `notice.actions` loop with a per-action enabled/disabled overlay and a lifecycle pill.**

## Overview

What exists at HEAD that this plan reads (do not re-build any of it):

- **`LogStore`** (`Sources/CopyNestCore/Logging/LogStore.swift`) exposes exactly the seam ui-19
  consumes: `recent(limit:source:minLevel:) async -> [LogEntry]` (newest-first, `ORDER BY
  timestamp DESC, id DESC`), `clear() async` (empties the table, adds NO "cleared" marker), and
  `export() async -> Data` (pretty-printed, sorted-keys, ISO-8601 JSON of `recent(limit:
  policy.maxEntries)`; metadata-only by construction). The store is a `final class Sendable`.
- **`LogEntry`** (`LogEntry.swift`): `id`, `timestamp`, `level: LogLevel`, `category: String`,
  `source: LogSource` (`.app` / `.notice`), `kind: NoticeKind?` (notice rows only), `action:
  NoticeAction?` (notice `.action` transitions only), `message: String` (metadata only, no content
  field). `Identifiable` + `Codable`.
- **`LogLevel`** (`LogLevel.swift`): `.debug` < `.info` < `.warning` < `.error`, `Comparable`,
  `CaseIterable`. **`LogSource`**: `.notice` / `.app`, `CaseIterable`.
- **`LogRetentionPolicy`** (`LogRetentionPolicy.swift`): `maxEntries` + `maxAge` + `minLevel`;
  `.debug` (~2,000 / 90 days / floor `.debug`), `.release` (~500 / 30 days / floor `.info`),
  and `.current` (the only place that reads `#if DEBUG`). The footer chip + retention line read
  this.
- **ui-18 rendering** (`Sources/CopyNestUI/Notifications/UserNoticeView.swift`): the
  `NoticeActionButtons` view loops `ForEach(notice.actions)` and styles each by
  `noticeActionStyle(for: descriptor.role)` (`.prominent`/`.bordered`/`.destructive`/
  `.deemphasized`). This is the loop ui-19 reuses. The file also has `NoticeSurfaceDensity`, a
  private `StatePill` (Snoozed/Closed only), and `UserNotice.iconName`/`.accent` (kind-only, so
  metadata-safe).
- **The action-as-data model** (`Sources/CopyNestCore/Notifications/`): `NoticeAction` (+ its
  stable `logToken`/`init?(logToken:)`), `NoticeActionDescriptor` (`id`+`title`+`role`),
  `NoticeActionRole`, `NoticeTransition` (the 8 cases the log records), `NoticeLifecycleState`
  (live: `.active`/`.snoozed`/`.closed`; note `.resolved` is deliberately NOT a live state),
  and `UserNotice.actions` (the per-kind action list, computed from `kind` + `detail`).
- **The dispatch contract** (`Sources/CopyNestApp/AppDelegate.swift`):
  `handleNoticeAction(_ action: NoticeAction, on notice: UserNotice)` maps a `(action, notice)`
  pair to a `NoticeCenter` transition or a folder/settings action, reading `folderID(from:notice)`
  off `notice.detail`. The panel banner and the menu-bar surfaces already dispatch through it; the
  Logs reuse it verbatim.
- **The Settings host** (`Sources/CopyNestUI/Settings/SettingsView.swift`): the `SettingsSection`
  enum (`general, view, capture, security, sync, keyboard`) drives a `NavigationSplitView`; the
  `detail(for:)` switch renders one body per case; `@AppStorage("settings.selectedSection")`
  persists the selection. `Tests/CopyNestUITests/SettingsSectionTests.swift` is the existing
  stability guard. `SettingsView` is constructed in exactly ONE place: `SettingsRoot(delegate:)`
  in `CopyNestApp.swift`, which the hand-hosted Settings `NSWindow` (`AppDelegate.openSettings`)
  also uses.

### What the shipped code does NOT carry (the design constraints this plan must solve)

These are the gaps between the light plan's assumptions and feature-16 as shipped. The design
below is shaped around them; they are restated in **Risks** and the summary.

1. **A `LogEntry` carries `kind` + `action` + `message`, never a full `UserNotice` and never the
   notice's stable per-notice id.** For the two singleton kinds (`oversizedImageSkipped`,
   `clipboardCaptureFailed`) `UserNotice.id == kind.rawValue`, so the kind IS the identity. For
   `watchedFolderAccessLost` the live id is `watchedFolderAccessLost:<folderUUID>`, and the UUID
   is **not a column** - the only per-folder discriminator the log persists is the folder DISPLAY
   NAME, embedded in the fixed message templates (`"Watched folder \(name) access lost"`,
   `"Stopped watching \(name)"`, `"Granted access to \(name)"`). So per-folder threading needs a
   bounded parse of the message (step 4), and an exact fix (a `notice_id` column) is a feature-16
   follow-up, out of ui-19 scope.
2. **Dispatching a live action needs the LIVE `UserNotice`** (its real `detail`/UUID, so
   `handleNoticeAction`'s `folderID(from:)` resolves the right folder). A log row alone cannot
   dispatch correctly. So `LogsViewModel` must be injected with a live-notice snapshot from
   `NoticeCenter` and the `handleNoticeAction` closure (step 2, the seam). The AppDelegate already
   owns both (`noticeCenter`, `handleNoticeAction`); ui-19 exposes a factory.
3. **`.resolved` is not a live `NoticeLifecycleState`** (resolving removes the entry; it lives only
   in the log). So the Logs pill MUST be derived from the log thread's newest transition, not from
   any live state (step 3). This actually confirms the light plan's "pill = newest recorded
   transition".
4. **ui-18's `NoticeActionButtons` has no per-action disabled/relabel hook** (it always renders
   enabled buttons). ui-19 EXTENDS it with an optional `actionState` provider defaulting to
   all-enabled, so the live card/banner are unchanged and the Logs feed the overlay (step 4). The
   private `StatePill` covers only Snoozed/Closed, so ui-19 adds its own four-state pill.
5. **`SettingsSection` persists via `@AppStorage`, not `@SceneStorage`** (changed after ui-09: the
   Settings window is a scene-less hand-hosted `NSWindow`). Appending a case still must not shift
   the persisted raw values (step 1).

## The design decisions, locked

1. **`SettingsSection.logs` is appended LAST.** The persisted `@AppStorage("settings.
   selectedSection")` key stores the `rawValue`; the existing six raw values must not move, so the
   new case goes at the end of `allCases` with `rawValue == "logs"`. A renamed/reordered existing
   case would reset a user's saved section to `.general`; the extended guard test pins this.

2. **All logic lives in a headless `LogsViewModel`; the view is dumb.** Mirroring
   `HistoryPanelViewModel`, the VM is the unit-testable seam: it owns the load `Task`, the three
   filters, the grouped timeline, and the maintenance actions. Its dependencies are injected so
   tests need no live app: a `LogReading` protocol (the store), a `live: () -> [NoticeEntry]`
   snapshot provider, an `onNoticeAction` dispatch closure, a `LogRetentionPolicy`, and a `now`.
   The view (`LogsTab`) only renders published state and forwards taps.

3. **Notice rows are grouped into per-notice threads; the pill is the newest transition.** App
   rows pass through one-for-one. `.notice` rows for one notice identity collapse into a single
   interactive `NoticeThread`; the thread's newest transition drives the lifecycle pill
   (`.posted`/`.reTriggered`/`.opened`/`.action` → Active, `.snoozed` → Snoozed, `.closed` →
   Closed, `.resolved`/`.suppressed` → Resolved). The thread keeps each transition's timestamp so
   a used action can show its time.

4. **Interactivity reuses ui-18's loop with a per-action overlay; honesty is the rule.** The
   thread feeds `NoticeActionButtons(notice:actionState:)` (the loop ui-18 already has, extended
   with an `actionState` closure). Per action: a used action renders disabled with a check + a
   spelled-out past-tense label and its time ("You stopped watching · 11:03"); an action that no
   longer applies (the thread is Resolved/Closed, or the notice is not live) renders dimmed and
   disabled; otherwise (the notice is live Active/Snoozed and the action was not used) the button
   is enabled and dispatches the LIVE notice through `onNoticeAction` → `handleNoticeAction`.

5. **Filter + search are client-side over one load.** Load `recent(limit: policy.maxEntries)` once
   (newest-first, already floored at the build level), then filter level/source/search in memory.
   The dataset is bounded (≤ 2,000 metadata rows) and small, so in-memory filtering is instant,
   composes the three filters cleanly, and keeps grouping stable without an async round-trip per
   keystroke. `recent(source:minLevel:)`'s params exist but are not used per-keystroke. Re-load
   only on appear and after Clear.

6. **The Logs detail is a Timeline, not a grouped `Form`.** Unlike the other six sections, the
   `LogsTab` body is a `VStack { toolbar; List; footer }`, so the detail container's
   `.formStyle(.grouped)` is a harmless no-op on it. No shell change; the `detail(for:)` switch
   just gets a `.logs` case.

7. **Metadata only, no screen-capture exclusion.** The view never calls a decrypt path, never
   reads a `ContentRef`, and renders only `LogEntry` fields + `UserNotice` metadata (kind/detail
   names). Export writes `LogStore.export()` verbatim (metadata JSON). The Logs window holds no
   clipboard content, so it keeps the default `sharingType` (no `.none` change). Stated as an
   invariant in the Security section.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Append `case logs` LAST to `SettingsSection`; add its `title` ("Logs") + `systemImage` ("list.bullet.rectangle"); add the `.logs` case to `detail(for:)` rendering `LogsTab(viewModel:)`. Thread an injected `LogsViewModel` factory into `SettingsView.init` (see step 1/2). |
| `Sources/CopyNestUI/Settings/LogsTab.swift` **(new)** | The Timeline view: toolbar (search + source segment + level segment), the `List` of timeline items (app row / notice thread row), and the footer (build chip + retention line + Export… + Clear all…). Owns the `@StateObject LogsViewModel`. Pure rendering + the NSSavePanel + the Clear confirm. |
| `Sources/CopyNestUI/Settings/LogsViewModel.swift` **(new)** | The headless seam: `@MainActor ObservableObject`. Loads `[LogEntry]`, holds the filters, exposes the filtered + grouped `[LogTimelineItem]`, the footer text, and `clear()`/`exportData()`. Plus the pure helpers (`NoticeThread`, the parser, the pill/used-action derivations, the footer text) so they unit-test without a view or a store. |
| `Sources/CopyNestCore/Logging/LogStore.swift` | Add `LogReading` protocol conformance (the read seam the VM injects): `protocol LogReading: Sendable { func recent(limit:source:minLevel:) async -> [LogEntry]; func clear() async; func export() async -> Data }`, with `extension LogStore: LogReading {}`. No behaviour change; the methods already exist with these exact signatures. (Protocol declared in a small `LogReading.swift` or alongside `LogStore`.) |
| `Sources/CopyNestUI/Notifications/UserNoticeView.swift` | EXTEND `NoticeActionButtons` with `var actionState: (NoticeAction) -> NoticeActionState = { _ in .enabled }`; in `actionButton`, apply `.disabled` and swap the label for a `.used`/`.notApplicable` state. The live card/banner pass nothing (default = today's behaviour). Add the public `NoticeActionState` enum + the pure `noticeActionPastTenseLabel(for:)`. |
| `Sources/CopyNestApp/AppDelegate.swift` | Add an internal factory `makeLogsViewModel() -> LogsViewModel?` (nil before bootstrap) that wires `logStore` (as `LogReading`), `live: { [weak self] in self?.noticeCenter?.inbox ?? [] }`, `onNoticeAction: { [weak self] in self?.handleNoticeAction($0, on: $1) }`, and `policy: .current`. No engine change; this only exposes the already-owned pieces. |
| `Sources/CopyNestApp/CopyNestApp.swift` | `SettingsRoot` passes `makeLogsViewModel: { delegate.makeLogsViewModel() }` into `SettingsView`. |
| `Tests/CopyNestUITests/SettingsSectionTests.swift` | Extend: `.logs` is `allCases.last`, title "Logs", non-empty symbol, `rawValue == "logs"` round-trips, AND the first six raw values + order are unchanged (the append-LAST stability guard). |
| `Tests/CopyNestUITests/LogsViewModelTests.swift` **(new)** | The headless contract: filter (level floor / source / search), grouping (app pass-through, notice collapse, folder-name threading), pill derivation, used-action overlay, debug-only level filter/badge, footer text from both policies, clear/export. See Test plan. |
| `docs/feature-implementation.md` | The "Settings ▸ Logs (ui-19)" row Planned → Shipped; note it reads feature-16 and reuses ui-18. |
| `docs/ui-design.md` §16 | The Logs subsection status PLANNED → SHIPPED; keep the mockup. Fix the stale "`notice_log` table" wording to the shipped single `app_log` table. |
| `docs/components/logging-arch.md` | The "ui-19 (planned)" lines → shipped; add the message-name threading limitation + the `notice_id`-column follow-up. |

**Untouched on purpose:** `LogEntry`/`LogLevel`/`LogRetentionPolicy`/`AppLog`/`LogMessage`
(feature-16 store internals), `NoticeCenter` (the engine; ui-19 only reads `inbox`), the six
existing Settings tab bodies, the panel/menu-bar notice surfaces (they keep the default
`actionState`).

## Step 1 · `SettingsSection.logs`, appended LAST (the stability rule)

The exact enum edit in `SettingsView.swift`:

```swift
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, view, capture, security, sync, keyboard, logs   // logs is LAST

    var title: String {
        switch self {
        // ...existing six...
        case .logs:     return "Logs"
        }
    }

    var systemImage: String {
        switch self {
        // ...existing six...
        case .logs:     return "list.bullet.rectangle"
        }
    }
}
```

And the `detail(for:)` case:

```swift
case .logs: LogsTab(viewModel: makeLogsViewModel())
```

Why LAST matters, concretely: `@AppStorage("settings.selectedSection")` persists the `rawValue`.
Appending `.logs` leaves `general/view/capture/security/sync/keyboard` at their existing string
values, so a user who last viewed Security still decodes to `.security`. Inserting `.logs`
anywhere else would not change the raw strings either (they are not ordinal), but reordering
`allCases` would change the sidebar order; the guard test pins both order and raw values. (There
is no ordinal/`Int`-raw dependency here, so the only true hazard is renaming an existing case; the
test catches it.)

The `@AppStorage` (not `@SceneStorage`) detail is load-bearing: the shipped comment in
`SettingsView` explains the scene-less host, and `@AppStorage` decode-fails safe to `.general` on
an unknown raw value, so even a downgrade that drops `.logs` is safe.

## Step 2 · `LogsViewModel` (the headless seam) + the data flow

The read seam, so the VM is testable without GRDB or an app. `LogStore` already has these exact
signatures, so conformance is empty:

```swift
public protocol LogReading: Sendable {
    func recent(limit: Int, source: LogSource?, minLevel: LogLevel?) async -> [LogEntry]
    func clear() async
    func export() async -> Data
}
extension LogStore: LogReading {}
```

The view model:

```swift
@MainActor
public final class LogsViewModel: ObservableObject {
    // Loaded feed (newest-first, already floored at the build level by the store).
    @Published public private(set) var entries: [LogEntry] = []
    @Published public private(set) var isLoading = false
    // Filters (client-side).
    @Published public var levelFilter: LogLevel? = nil          // nil = All; never below the floor
    @Published public var sourceFilter: LogSource? = nil        // nil = All
    @Published public var searchText: String = ""

    private let store: LogReading
    private let live: () -> [NoticeEntry]                       // live notices for dispatch/match
    private let onNoticeAction: (NoticeAction, UserNotice) -> Void
    public let policy: LogRetentionPolicy
    private let now: () -> Date

    // Internal so tests await it (the fix-03 no-sleep rule).
    var loadTask: Task<Void, Never>?

    public init(store: LogReading,
                live: @escaping () -> [NoticeEntry] = { [] },
                onNoticeAction: @escaping (NoticeAction, UserNotice) -> Void = { _, _ in },
                policy: LogRetentionPolicy = .current,
                now: @escaping () -> Date = Date.init) { /* store deps */ }

    public func onAppear() { load() }

    func load() {
        isLoading = true
        loadTask = Task { [weak self] in
            guard let self else { return }
            let rows = await self.store.recent(limit: self.policy.maxEntries, source: nil, minLevel: nil)
            guard !Task.isCancelled else { return }
            self.entries = rows
            self.isLoading = false
        }
    }

    /// The filtered + grouped feed the view renders, newest-first.
    public var timeline: [LogTimelineItem] {
        Self.buildTimeline(
            from: Self.filter(entries, level: levelFilter, source: sourceFilter, search: searchText),
            live: live()
        )
    }

    public func clear() {
        Task { [weak self] in await self?.store.clear(); self?.load() }   // reloads to empty
    }
    public func exportData() async -> Data { await store.export() }

    public func dispatch(_ action: NoticeAction, on liveNotice: UserNotice) {
        onNoticeAction(action, liveNotice)
        // The action also re-fires NoticeCenter.onLog -> a new app_log row; reload so the thread
        // reflects it (pill + used-action update) without closing Settings.
        load()
    }
}
```

`LogTimelineItem` is the rendered unit, newest-first:

```swift
public enum LogTimelineItem: Identifiable {
    case app(LogEntry)                 // one-line row
    case notice(NoticeThread)          // expandable interactive card
    public var id: String { … }        // entry.id / thread.id
}
```

The load is one `Task` started on `onAppear`; `isLoading` gates a `ProgressView`; an empty
`timeline` after load shows the placeholder. `dispatch` reloads after acting so the Logs reflect
the new transition (the action button flips to its used/past-tense state on the next render).

### What is `.app` vs `.notice`

`LogTimelineItem` is decided by `entry.source`: `.app` rows become `.app(entry)`; consecutive
`.notice` rows for one identity become one `.notice(thread)`. Source is the single discriminator;
no message inspection is needed for the app/notice split (only for per-folder threading, below).

## Step 3 · The notice thread, the pill, and the used-action set (pure)

A `NoticeThread` is built by grouping the filtered `.notice` entries by a `NoticeThreadKey`, then
deriving the pill and the used-action map. All of this is pure (functions over `[LogEntry]` +
`[NoticeEntry]`), so it unit-tests with hand-built entries and no store.

```swift
public struct NoticeThread: Identifiable {
    public let id: String                 // the thread key
    public let kind: NoticeKind
    public let entries: [LogEntry]        // this thread's rows, newest-first
    public let postedEntry: LogEntry      // newest .posted/.reTriggered row (the headline)
    public let pill: NoticeLogPill        // newest transition -> Active/Snoozed/Closed/Resolved
    public let used: [NoticeAction: Date] // action -> time of its newest use
    public let liveNotice: UserNotice?    // matched live entry, or nil (historical)
    public let displayNotice: UserNotice  // live if matched, else reconstructed from kind/detail
}

public enum NoticeLogPill: Equatable { case active, snoozed, closed, resolved }
```

**The thread key** (`Self.threadKey(for entry:) -> String`, `.notice` only):
- `oversizedImageSkipped`, `clipboardCaptureFailed` → `kind.rawValue` (these are singletons, so
  the kind is the identity and equals the live `UserNotice.id`).
- `watchedFolderAccessLost` → `kind.rawValue + "\u{1F}" + folderName`, where `folderName =
  NoticeLogParse.folderName(from: entry.message)` (step 4). The folder name is the only per-folder
  signal the log persists.

**The pill** (`Self.pill(for entries:) -> NoticeLogPill`): map the NEWEST entry's transition. The
transition is reconstructed from the entry (it carries `action` for `.action` rows; otherwise the
message prefix the store wrote distinguishes posted/snoozed/closed/suppressed/resolved/opened).
To avoid parsing the message for the transition, the cleaner read is the entry's `(action, level,
category, message-prefix)` already encodes it; the mapping:
- newest is an `.action(.later)` or a `Snoozed notice:` message → `.snoozed`
- newest is `.action(.dismiss)` or a `Closed notice:` message → `.closed`
- newest is a `Resolved notice:` or `Muted notice` message → `.resolved`
- otherwise (posted / re-triggered / granted / opened / any functional action that leaves it
  live) → `.active`

  (The robust form: persist a transition token. Since feature-16 does not, the pill reads the
  newest entry's `action` first and falls back to the message prefix the store emits; both are
  unit-pinned against the exact strings in `LogStore.logMessage`.)

**The used-action map** (`Self.used(in entries:) -> [NoticeAction: Date]`): for each entry, the
action it represents (`entry.action` for `.action` rows; `Snoozed…` → `.later`, `Closed…` →
`.dismiss`, `Muted…` → `.suppressAdvisory`) maps to the newest such entry's `timestamp`. This is
what disables the button the user already used and stamps its time.

**Live match** (`Self.matchLive(kind:folderName:in live:) -> UserNotice?`): find a `NoticeEntry`
whose `notice.kind == kind` and, for folder notices, whose `detail.folderDisplayName == folderName`,
whose `state` is `.active`/`.snoozed` (a `.closed` live entry stays interactive too; a thread with
no matching live entry is historical). The matched `notice` is the LIVE one (real UUID detail), so
dispatch through `onNoticeAction` resolves the right folder.

**The display notice** (`displayNotice`): the live notice when matched (perfect title/message/
actions); otherwise reconstructed from `kind` for layout only:
- folder → `UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: folderName ?? "this folder")`
- oversize → `UserNotice.oversizedImage(limitBytes: 0)` (its action list is cap-independent)
- captureFailed → `UserNotice.captureFailed(reason: NoticeLogParse.failureReason(from: postedEntry.message) ?? .unreadable)`

The reconstruction only ever drives `displayNotice.actions` (the button list) and the icon; the
ROW'S MESSAGE LINE uses `postedEntry.message` (the exact metadata string the store wrote), so no
reconstruction can introduce a wrong figure. For a historical thread every functional button is
disabled anyway, so the synthesized folder UUID is never dispatched.

## Step 4 · Interactive-but-honest notices (the per-action overlay)

ui-19 reuses ui-18's `ForEach(notice.actions)` loop and its role→style map verbatim; it adds ONE
thing: a per-action state the loop consults. The extension to `NoticeActionButtons`:

```swift
public enum NoticeActionState: Equatable {
    case enabled                       // live + not used: dispatches
    case used(label: String, at: Date) // already taken: disabled, check + past-tense label + time
    case notApplicable                 // dimmed + disabled (resolved/closed, or no live notice)
}

struct NoticeActionButtons: View {
    let notice: UserNotice
    var density: NoticeSurfaceDensity = .popover
    var actionState: (NoticeAction) -> NoticeActionState = { _ in .enabled }   // NEW, default = today
    let onAction: (NoticeAction, UserNotice) -> Void
    // body: ForEach(notice.actions) { actionButton($0) }   // UNCHANGED loop + role styling
}
```

In `actionButton`, after picking the style by role (unchanged), apply the state:
- `.enabled` → today's button; tap fires `onAction(descriptor.id, notice)`.
- `.used(label, at)` → `.disabled(true)`, label becomes a checkmark + `label` + " · " + `HH:mm`
  (e.g. "✓ You stopped watching · 11:03"); no dispatch.
- `.notApplicable` → `.disabled(true)` + `.opacity(0.38)` (the ux `.btn.sm.off` look); no dispatch.

The Logs row computes the state per descriptor:

```swift
func state(for action: NoticeAction, in thread: NoticeThread) -> NoticeActionState {
    if let at = thread.used[action] {
        return .used(label: noticeActionPastTenseLabel(for: action), at: at)
    }
    // Live + actionable -> enabled; otherwise the action no longer applies.
    if let _ = thread.liveNotice, thread.pill == .active || thread.pill == .snoozed {
        return .enabled
    }
    return .notApplicable
}
```

`noticeActionPastTenseLabel(for:)` is the pure spelled-out map (mirrors `LogStore.actionMessage`,
shorter for a button):

| action | label |
|---|---|
| `.stopWatchingFolder` | "You stopped watching" |
| `.grantFolderAccess` | "You granted access" |
| `.disableFolderWatching` | "You turned off folder watching" |
| `.disableCapture` | "You disabled capture" |
| `.raiseLimit` | "You raised the limit" |
| `.suppressAdvisory` | "Muted" |
| `.later` | "Snoozed" |
| `.dismiss` | "Closed" |

An enabled tap calls `viewModel.dispatch(descriptor.id, on: thread.liveNotice!)` (guaranteed
non-nil in the `.enabled` branch), which routes to `handleNoticeAction` and reloads. So a folder
notice that is still Active in the menu bar can be granted/stopped straight from the Logs, and the
row then re-renders with that action used + the pill updated. This satisfies "an Active or Snoozed
notice's buttons still dispatch" and "actions that no longer apply are dimmed".

`NoticeLogParse` (pure, in `LogsViewModel.swift`): `folderName(from:)` matches the four fixed
folder templates `LogStore` emits and returns the name (nil on no match → the empty-name thread);
`failureReason(from:)` reads `"Capture failed: \(reason.rawValue)"`. Both are metadata-only (a
display name / a fixed token) and unit-pinned against the exact `LogStore` strings, so a wording
change in the store that breaks the parse fails a test rather than silently mis-threading.

## Step 5 · Filter + search (client-side)

```swift
static func filter(_ entries: [LogEntry], level: LogLevel?, source: LogSource?, search: String) -> [LogEntry] {
    entries.filter { e in
        (level == nil || e.level >= level!) &&         // floor already applied at write; this only narrows up
        (source == nil || e.source == source) &&
        (search.isEmpty || e.message.localizedCaseInsensitiveContains(search)
                         || e.category.localizedCaseInsensitiveContains(search))
    }
}
```

- **Level** filter offers All / Info / Warning / Error, plus **Debug only when `policy.minLevel ==
  .debug`** (DEBUG builds). `showsDebugLevel: Bool { policy.minLevel == .debug }` drives the
  segment. Because the store floored at write, `level >= level!` can never surface something below
  the floor; a RELEASE build simply has no `.debug` rows and no Debug segment.
- **Source** filter: All / Notices / App (`nil` / `.notice` / `.app`).
- **Search**: case-insensitive substring over the metadata `message` (and `category`). There is no
  content here, so nothing to mask; the search box placeholder is "Search messages…".
- Search runs over the loaded array (after grouping is recomputed from the filtered entries), so a
  search that hides a thread's posted row still groups the surviving transition rows sensibly (the
  thread headline falls back to the newest surviving entry if the posted row is filtered out).

Why client-side over `recent(source:minLevel:)`: one load, then three composable filters with zero
async latency per keystroke, stable grouping, and no re-query storm. The store params stay
available for a future server-side mode but are not needed for ≤ 2,000 metadata rows.

## Step 6 · Maintenance (Clear all + Export…)

**Clear all** (no undo): a confirmation dialog, then `LogStore.clear()` + reload to empty.

```swift
// In LogsTab:
.confirmationDialog("Clear all log entries?", isPresented: $confirmingClear) {
    Button("Clear All", role: .destructive) { viewModel.clear() }
    Button("Cancel", role: .cancel) {}
} message: { Text("This permanently deletes the activity log. It can't be undone.") }
```

`clear()` empties `app_log` and adds NO "cleared" marker (the store pins this), so the timeline
goes empty; the VM's `load()` after clear refreshes it.

**Export…** (NSSavePanel → metadata JSON): the panel is AppKit/main-actor, so it lives in the
view; the VM only supplies the bytes.

```swift
private func presentExportPanel() {
    let panel = NSSavePanel()
    panel.allowedContentTypes = [.json]
    panel.nameFieldStringValue = "CopyNest-activity-log-\(Self.fileDateStamp()).json"
    panel.title = "Export Activity Log"
    guard panel.runModal() == .OK, let url = panel.url else { return }
    Task {
        let data = await viewModel.exportData()    // LogStore.export(): pretty, sorted, ISO-8601
        try? data.write(to: url)                    // metadata only by construction
    }
}
```

`LogStore.export()` already serializes `recent(limit: policy.maxEntries)` as metadata-only JSON
(`LogEntry` has no content field), so there is nothing to strip or mask; ui-19 just writes the
bytes to the chosen URL. (`.json` content type + a dated filename; the data is JSON, not "text".)

## Step 7 · States, style, and the footer

- **Loading:** `isLoading` true until the first `load()` resolves → a centered `ProgressView`.
- **Empty:** after load, `timeline.isEmpty` → a placeholder ("No activity logged yet." with a
  secondary caption). A filter/search that hides everything shows "No matching entries."
- **Style:** the `LogsTab` body is `VStack(spacing: 0) { toolbar; List(timeline) { row }; footer }`,
  matching the §16 Timeline (toolbar on top, scrollable list, footer pinned). It is NOT a `Form`,
  so the detail container's `.formStyle(.grouped)` is a no-op; the `.navigationTitle("Logs")` from
  the shell still applies. App rows are one line (timestamp · level badge · `category` · message);
  notice rows expand to the card (icon · title · count badge · pill · message · action loop).
- **Footer:** the build chip + retention line read `LogRetentionPolicy.current` (injected as
  `policy`), so they reflect the actual build with no `#if DEBUG` in the view:

```swift
static func buildChipText(for policy: LogRetentionPolicy) -> String {
    policy.minLevel == .debug ? "DEBUG" : "RELEASE"
}
static func retentionText(for policy: LogRetentionPolicy) -> String {
    let entries = NumberFormatter.localizedString(from: NSNumber(value: policy.maxEntries), number: .decimal)
    let days = Int(policy.maxAge / 86_400)
    let levels = policy.minLevel == .debug ? "all levels" : "\(policy.minLevel.rawValue.capitalized) and up"
    return "Keeping last \(entries) entries · \(days) days · \(levels)"
}
```

DEBUG → "Keeping last 2,000 entries · 90 days · all levels" (matches the ux §16 footer); RELEASE →
"Keeping last 500 entries · 30 days · Info and up". Both derive from the policy, so the test passes
each policy explicitly and asserts the string. The footer also holds the Export… and Clear all…
buttons (right-aligned, per the mockup).

Visual target: `ux-design.html` §16 (toolbar segments, `.lrow`/`.lrow.notice`, `.lvl` badges,
`.nstate` pills, `.btn.sm.done`/`.off`, the `.chose` "You raised the limit · 1:49 PM" span, the
`.logs-foot` chip + retention + Export/Clear).

## Security / invariants (stated explicitly)

- **Metadata only, no decrypt, ever.** The view reads only `LogEntry` fields (which have no
  content field by construction) and `UserNotice` metadata (kind/detail names). It calls no
  `HistoryQuery`/`CryptoBox`/`ContentRef` path. There is no code path from the Logs to clipboard
  bytes.
- **Export is metadata only.** It writes `LogStore.export()` verbatim, which serializes
  metadata-only `LogEntry` rows; nothing to mask or strip.
- **No screen-capture exclusion needed.** The Logs hold no clipboard content, so the Settings
  window keeps its default `sharingType` (no `.none`). State by absence: ui-19 touches no
  `ScreenCapturePolicy`/window-sharing code.
- **The level filter cannot drop below the build floor.** Nothing below `policy.minLevel` was ever
  persisted (feature-16 floors at write), and `filter` only narrows upward; the Debug segment is
  hidden under RELEASE.
- **The suppression invariant is untouched.** ui-19 never reads or writes `suppressedNotices`; a
  `.suppressAdvisory` dispatched from the Logs flows through the same `handleNoticeAction` →
  `NoticeCenter.suppress` guard that rejects a permission kind. The Logs cannot silence anything
  the engine would not.
- **Dispatch acts on the LIVE notice only.** An enabled button dispatches `thread.liveNotice`
  (real detail/UUID); a historical/reconstructed notice is never dispatched (its buttons are
  `.notApplicable`/disabled), so the synthesized folder UUID can never reach `handleNoticeAction`.
- **Enum stability.** `.logs` is appended LAST; the persisted `selectedSection` raw values are
  unchanged (guard test). No existing section is renamed or reordered.

## Test plan

XCTest, UI target. The headless surface is `LogsViewModel` + its pure statics + the extended
`SettingsSection`; the actual rendering, the NSSavePanel, and a live dispatch are handed to the
user. The store-backed cases use the real `LogStore` over an in-memory `ClipStore` (the feature-16
harness: a `:memory:` `ClipStore` whose `dbQueue` already has the `app_log` table), awaiting
`loadTask?.value` instead of sleeping (the fix-03 determinism rule). The pure cases build
`[LogEntry]`/`[NoticeEntry]` values directly, no store.

### `SettingsSectionTests.swift` (extended)

| # | Test | Locks in |
|---|---|---|
| E1 | `testLogsIsLastCase` | `SettingsSection.allCases.last == .logs` and `allCases == [.general, .view, .capture, .security, .sync, .keyboard, .logs]` (append-LAST order). |
| E2 | `testLogsHasTitleAndSymbol` | `SettingsSection.logs.title == "Logs"`, `systemImage` non-empty (`"list.bullet.rectangle"`). |
| E3 | `testExistingRawValuesUnchanged` | the first six raw values are exactly `general/view/capture/security/sync/keyboard` and `.logs.rawValue == "logs"` round-trips (the persisted selection cannot shift). |

### `LogsViewModelTests.swift` (new)

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testFilterBySourceNoticeVsApp` | source filter | `filter(mixed, source: .notice)` keeps only `.notice`; `.app` keeps only `.app`; `nil` keeps all. |
| 2 | `testFilterByLevelNarrowsUpwardOnly` | level floor honored | with `level: .warning`, `.info` rows drop, `.warning`/`.error` stay; a `.debug` row is absent under a `.release`-loaded set. |
| 3 | `testSearchMatchesMessageAndCategoryCaseInsensitive` | search | "vs code" matches "Copied 4 bytes from VS Code · text"; "capture" matches by category; no false positives. |
| 4 | `testAppRowsPassThroughOneForOne` | app mapping | N `.app` entries → N `.app` timeline items, newest-first, none grouped. |
| 5 | `testNoticeTransitionsCollapseIntoOneThread` | grouping | posted+snoozed+action for `oversizedImageSkipped` → ONE `.notice` thread whose `entries` holds all three. |
| 6 | `testTwoFoldersThreadSeparatelyByName` | folder threading | two `watchedFolderAccessLost` posts with different folder names → two threads (keyed by name); same name → one thread. |
| 7 | `testPillIsNewestTransition` | pill derivation | newest `.snoozed` → `.snoozed`; newest `.closed` → `.closed`; newest `.resolved`/`Muted` → `.resolved`; newest posted/grant → `.active`. |
| 8 | `testUsedActionDisabledWithPastTenseAndTime` | used-action overlay | a thread with `.action(.stopWatchingFolder)@11:03` → `state(.stopWatchingFolder) == .used("You stopped watching", 11:03)`. |
| 9 | `testUnusedActionEnabledOnlyWhenLiveAndActionable` | live gating | live Active match → unused action `.enabled`; no live match (resolved) → `.notApplicable`. |
| 10 | `testResolvedThreadDimsAllFunctionalActions` | "no longer applies" | a `.resolved` thread → every non-used action `.notApplicable`. |
| 11 | `testPastTenseLabelMap` | label map | each `NoticeAction` maps to its spelled-out label (the table in step 4). |
| 12 | `testFolderNameParserMatchesStoreTemplates` | parser ↔ store | `NoticeLogParse.folderName` extracts the name from each exact `LogStore` template; nil on a non-folder message. |
| 13 | `testDebugLevelSegmentAndBadgeVisibleOnlyUnderDebugPolicy` | DEBUG-only | `showsDebugLevel(.debug) == true`, `showsDebugLevel(.release) == false`. |
| 14 | `testFooterRetentionTextFromPolicy` | footer | `retentionText(.debug) == "Keeping last 2,000 entries · 90 days · all levels"`; `retentionText(.release) == "Keeping last 500 entries · 30 days · Info and up"`; `buildChipText` "DEBUG"/"RELEASE". |
| 15 | `testLoadPopulatesNewestFirst` | async load | store-backed: append three entries; `onAppear`; `await loadTask?.value` → `entries` newest-first, count 3. |
| 16 | `testClearEmptiesTheTimeline` | clear | store-backed: append, `clear()`, await → `entries.isEmpty`, no "cleared" row. |
| 17 | `testExportReturnsMetadataJSONWithNoContentSubstring` | export | store-backed: append a capture line for a `ghp_…`-shaped value (the LINE is shape-only) + a notice; `exportData()` is non-empty JSON that round-trips to the same entries and contains no token/no content (mirrors the feature-16 no-content export test). |
| 18 | `testDispatchForwardsLiveNoticeAndReloads` | dispatch seam | inject a spy `onNoticeAction`; a live Active folder thread; `dispatch(.stopWatchingFolder, on: live)` → the spy got the LIVE notice (with its real detail), and `load()` ran. |

### Handed to the user (live pass)

- The actual Timeline render (app one-liners, notice cards, the `.lvl` badges, the four `.nstate`
  pill colors, the used-button check + "You … · HH:mm" span, the dimmed `.off` buttons).
- The **Export…** NSSavePanel (choose a path; the file is metadata-only JSON; open it and confirm
  no clipboard content).
- The **Clear all…** confirm dialog (cancel keeps the log; confirm empties it).
- A **live dispatch from the Logs**: with a real folder-access-lost notice active (drop a watched
  folder's access), open Settings ▸ Logs, click Grant/Stop on that row, confirm it acts (the
  folder is granted/removed) and the row flips to the used/past-tense state with the pill updated.
- The persisted-selection check: open Settings ▸ Logs, close, reopen → still on Logs (the
  `@AppStorage` round-trip; same as ui-09's live check, now with seven sections).

Suite baseline is **641** (`PROGRESS.md`, feature-16 entry, `607 → 641`). This adds 3 enum cases +
18 VM cases = **≈662** (+21). No ripple expected (the additions are a new section + a new VM; the
existing six tabs and the notice surfaces keep the default `actionState`).

## Done-criteria checklist

Restated from `ui-19-settings-logs.md` "Done when", each with how it's verified.

- [ ] **Settings shows a Logs section as a newest-first Timeline.** App actions (captures/pastes,
      expiries, security, settings, startup-with-version) as one-line rows; notices expand with
      their actions; all metadata only. *Verify:* enum tests E1-E3 + VM tests 4-5 (mapping) +
      the live render pass + the Security invariant (no decrypt path).
- [ ] **A logged notice's already-used action is disabled with the chosen action shown; an Active
      notice's buttons still dispatch; the pill reads the newest transition.** *Verify:* VM tests
      7-11, 18 + the live dispatch pass.
- [ ] **Filter by level/source and search work; the level filter respects the build floor; the
      footer shows the DEBUG/RELEASE chip + retention; Clear empties the store; Export writes a
      metadata-only file.** *Verify:* VM tests 1-3, 13-14, 16-17 + the Export/Clear live pass.
- [ ] **Adding the section did not reset the persisted Settings selection.** *Verify:* enum tests
      E1/E3 (append-LAST, raw values unchanged) + the reopen live check.
- [ ] **`swift build` (0 warnings) and `swift test` green (≈662).**

## Risks / open questions

1. **Per-folder threading relies on the message-embedded folder name (gap #1).** feature-16 does
   not persist the notice's stable id, so two `watchedFolderAccessLost` notices are told apart only
   by the folder DISPLAY NAME parsed from the fixed message templates. Two folders sharing a
   display name collapse into one thread (rare). Mitigation: the parser is unit-pinned to the exact
   `LogStore` strings (test 12), so a store-wording change breaks a test rather than silently
   mis-threading. **Clean fix (out of ui-19 scope):** add a nullable `notice_id` column to
   `app_log` in feature-16 carrying `UserNotice.id`; then ui-19 groups + matches exactly with no
   parse. Flagged for a feature-16 follow-up.
2. **Interactivity needs the live `NoticeCenter` seam (gap #2).** `LogsViewModel` is injected with
   `live: () -> [NoticeEntry]` and `onNoticeAction`. This couples the Settings VM to the engine for
   reads only (no engine change). A simpler read-only-log variant (all buttons disabled, no
   dispatch) was considered and rejected: the prompt and ux §16 require an Active/Snoozed notice to
   stay actionable from the log.
3. **The pill/used reconstruction reads the transition off `(action, message-prefix)`.** Because
   `app_log` stores the message, not a transition token, the pill maps the newest entry's `action`
   first and falls back to the exact message prefixes `LogStore.logMessage` emits. Tests 7 and 8
   pin those strings; the `notice_id`-column follow-up could also add a transition token to make
   this read-by-column instead of read-by-prefix.
4. **`dispatch` reloads the whole feed after acting.** Acceptable: the dataset is small and the
   reload is the simplest way to reflect the new transition (pill + used-action). If a flicker
   shows in the live pass, an in-place thread update is a later optimization, not a correctness
   issue.
5. **No live automation this loop.** The render, the save panel, the confirm dialog, and a live
   dispatch are the user's checks (the standing preference: ask before any `copynest-ui-automation`
   pass). The headless logic (the only unit-testable part) is fully covered.

---
*Generated: 2026-06-27*
*Based: docs/plan/ui-19-settings-logs.md, docs/plan/ui-09-settings-sidebar-nav-detailed.md + ui-05-preview-pane-peek-detailed.md (format/depth model), docs/components/logging-arch.md (feature-16 contract + message catalog + onLog→LogEntry mapping), docs/ui/ux-design.html §16 (the chosen Timeline) + gallery.html #logs, docs/ui-design.md §16, CLAUDE.md §6, source at HEAD e3a5a0a: Sources/CopyNestCore/Logging/{LogStore,LogEntry,LogLevel,LogRetentionPolicy,AppLog}.swift, Sources/CopyNestCore/Notifications/{NoticeAction,NoticeLifecycle,UserNotice}.swift, Sources/CopyNestUI/Notifications/UserNoticeView.swift, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift (the VM test-seam pattern), Sources/CopyNestApp/{AppDelegate,CopyNestApp}.swift, Tests/CopyNestUITests/SettingsSectionTests.swift, Tests/CopyNestCoreTests/ClipStoreTestCase.swift, docs/plan/PROGRESS.md (641 baseline)*
*Prompt: Expand the ui-19 light plan into an implementation-ready plan for the Settings ▸ Logs Timeline: SettingsSection.logs appended LAST (enum-stability guard), a headless LogsViewModel (injected LogReading store + live NoticeCenter snapshot + handleNoticeAction dispatch + policy + now) that loads [LogEntry] newest-first and groups .notice rows into per-notice threads, app rows as one line and notice rows reusing ui-18's notice.actions loop with a per-action enabled/disabled overlay + a four-state lifecycle pill, client-side level/source/search filtering, NSSavePanel export + confirm-dialog clear, a policy-derived footer, and the headless-first test plan; metadata-only throughout, surfacing the feature-16/ui-18 gaps (no notice-id column, no per-action disable hook, @AppStorage not @SceneStorage, .resolved not a live state).*
