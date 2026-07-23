# Logging (activity log store)
#copynest/logging #arch

**Related**:

> [[notifications-arch]]: the notice engine that fires the `onLog` events this store persists
> [[design]]: §7.7 Observability, the product-level statement of the activity log
> [[ui-design]]: §16, the Settings ▸ Logs Timeline surface (ui-19, shipped) that reads this store
> [[findings]]: the random-UUID tiebreak finding (2026-06-28) that fix-07 resolves

The logging subsystem (feature-16) is a metadata-only activity log. It records the important
app actions (captures, pastes, skips, expiries, security events, behaviour-changing settings,
startup with version) and every notice transition as content-free rows in a new `app_log`
table inside the existing history database. feature-16 is the backend: the store, the message
builders, and the wiring. ui-19 (shipped) is the Settings ▸ Logs view that renders it as a
newest-first Timeline; see "Settings ▸ Logs view (ui-19)" below.

No clipboard content ever reaches this store, by construction. A capture line names the SHAPE
of a copy (source app, type, byte size, filenames), never the payload. That invariant is the
release-blocker for the whole subsystem; see the Security section.

## Links
- [GRDB DatabaseQueue](https://swiftpackageindex.com/groue/GRDB.swift/documentation/grdb/databasequeue)
- [nspasteboard.org conventions](https://nspasteboard.org)

**Internal**:

- Sources/CopyNestCore/Logging/LogLevel.swift
- Sources/CopyNestCore/Logging/LogEntry.swift
- Sources/CopyNestCore/Logging/LogRetentionPolicy.swift
- Sources/CopyNestCore/Logging/AppLog.swift
- Sources/CopyNestCore/Logging/LogMessage.swift
- Sources/CopyNestCore/Logging/LogStore.swift
- Sources/CopyNestCore/Logging/LogReading.swift (the read seam ui-19 injects)
- Sources/CopyNestUI/Settings/LogsViewModel.swift (ui-19 headless view model)
- Sources/CopyNestUI/Settings/LogsTab.swift (ui-19 Timeline view)
- Sources/CopyNestUI/Settings/SettingsView.swift (the `SettingsSection.logs` case + factory)
- Sources/CopyNestUI/Notifications/UserNoticeView.swift (`NoticeActionState` overlay + `noticeActionPastTenseLabel`)
- Sources/CopyNestApp/AppDelegate.swift (`makeLogsViewModel` factory)
- Sources/CopyNestCore/Storage/ClipStore.swift (the v3 `app_log` migration)
- Sources/CopyNestCore/Models/Settings.swift (`AppSettings.changeMessages(since:)`)
- Sources/CopyNestCore/Notifications/NoticeAction.swift (`logToken` / `init?(logToken:)`)
- Sources/CopyNestCore/Capture/CaptureCoordinator.swift (capture + skip lines)
- Sources/CopyNestCore/Capture/ScreenshotWatcher.swift (folder detection line)
- Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift (reveal line)
- Sources/CopyNestApp/AppDelegate.swift (store construction + `onLog` swap + app-action lines)
- docs/plan/feature-16-notice-log-store-detailed.md
- docs/plan/ui-19-settings-logs-detailed.md

## Purpose

A clipboard manager that holds secrets needs an honest record of what it did without ever
writing down what it copied. The activity log is that record: enough to answer "why did this
clip not get captured", "when did the panel last lock", or "which settings changed" from a
read-only timeline, with a hard guarantee that the timeline carries metadata only.

The store is small on purpose. It owns one table, two ingress paths, a build-keyed retention
ring-buffer, and a level floor enforced at write. Everything security-sensitive (deciding what
a line may say) lives in pure builders that are unit-tested without a live store or app.

## Type inventory

All types live in `Sources/CopyNestCore/Logging/`. Core only (Foundation + GRDB + os), no UI
imports, so the store stays auditable and the message builders stay headless-testable.

| Type | File | Role |
|---|---|---|
| `LogLevel` | `LogLevel.swift` | `.debug` / `.info` / `.warning` / `.error`. `String`-raw + `Codable` for a stable column and export, `Comparable` so the retention floor is a `>=` check. |
| `LogSource` | `LogLevel.swift` | `.notice` (a notice transition) or `.app` (a direct app action). Backs ui-19's source filter; the two append paths set it. |
| `LogEntry` | `LogEntry.swift` | One metadata-only row. NO content field by construction. `kind`/`action`/`noticeID` are non-nil only on notice rows; `noticeID` (the notice's stable `UserNotice.id`) lets ui-19 thread one notice's transitions without parsing the message. Custom `Codable` encodes `action` via its `logToken` and `kind` via its rawValue, so the DB column and the JSON export never drift if the enums are refactored. A fetch-only `rowid: Int64?` (fix-07) carries SQLite's implicit insertion-order rowid back for the newest-first tiebreak; it has no `CodingKeys` case, so it is never encoded and decodes as `nil` (only a row read back from the store carries one). |
| `LogReading` | `LogReading.swift` | The read seam ui-19's `LogsViewModel` injects (`recent` / `clear` / `export`), so the view model is unit-testable without GRDB. `Sendable`; `LogStore` conforms with an empty extension (the signatures already match). Everything it returns is metadata only. |
| `LogRetentionPolicy` | `LogRetentionPolicy.swift` | `maxEntries` + `maxAge` + `minLevel`. Build-keyed `.debug` / `.release` / `.current`; injected into the store so the floor and ring-buffer tests run the same regardless of how the test process was compiled. |
| `AppLogging` / `AppLog` / `NoopAppLog` | `AppLog.swift` | The injectable shim the app-action call sites write to. `AppLog` stamps a `LogEntry(source: .app)` and hands it to a fire-and-forget sink; `NoopAppLog` for unwired sites and tests. |
| `LogMessage` | `LogMessage.swift` | Pure, content-free builders for the app-action lines (`stored`, `paste`, `copyToClipboard`, `skip`) + the shared `formatBytes`. Centralized so the no-content invariant is unit-testable in isolation. |
| `LogStore` | `LogStore.swift` | The GRDB store over `app_log`: `append`, `recent`, `purge`, `clear`, `export`, plus the `onLog → LogEntry` mapping statics. A `final class Sendable`, matching `ClipStore`. |

`NoticeAction.logToken` (added to `NoticeAction.swift`) is the stable string token for the
`action` column and the export. It is a hand-written map, not a `rawValue`, so the on-disk token
stays stable even if a case is renamed; a new case with no token fails the round-trip test.

## The `app_log` table and v3 migration

The table lives in the SAME database as `items`/`payloads`, created by an additive `v3`
migration in `ClipStore`'s single migrator (`ClipStore.swift`). Keeping all schema in one
migrator is the established discipline (`HistoryQuery` and `LogStore` read the shared queue but
do not own migrations), and a single migrator avoids two racing on first launch. `LogStore`
takes the shared `dbQueue`, so it inherits the same `prepareDatabase` and the SQLCipher key once
feature-10 lands.

| Column | Type | Null? | Source |
|---|---|---|---|
| `id` | TEXT (PK) | no | `LogEntry.id.uuidString` |
| `timestamp` | DOUBLE | no | `timeIntervalSince1970` |
| `level` | TEXT | no | `LogLevel.rawValue` |
| `category` | TEXT | no | the os.Logger-style category string |
| `source` | TEXT | no | `LogSource.rawValue` |
| `kind` | TEXT | yes | `NoticeKind.rawValue` (notice rows only) |
| `action` | TEXT | yes | `NoticeAction.logToken` (action transitions only) |
| `notice_id` | TEXT | yes | `UserNotice.id` (notice rows only); ui-19 groups one notice's transitions on it without parsing the message |
| `message` | TEXT | no | metadata-only string |

Writes are append-only `INSERT`; reads are newest-first (`ORDER BY timestamp DESC, rowid DESC`,
SQLite's implicit `rowid` - insertion order - as the deterministic same-timestamp tiebreak). The
`recent()` fetch and the `purge()` keep-set share this order through one `LogStore.newestFirstOrder`
constant, so the two queries can't drift apart. The tiebreak used to be the `id` column, but that is
a random `UUID()` with no insertion order: two events stamped in the same synchronous call (an
`.action` then a `.resolved`, back to back) could round to the same stored timestamp and then order
randomly, which is what let a resolved notice occasionally show as Active (fix-07; see
[[findings]]). `LogsViewModel.buildTimeline`/`newestEntry` mirror the same rule client-side (a shared
`isOlder` comparator: timestamp, then `rowid` when both entries carry one, then `id.uuidString` as
the fallback for in-memory-only entries). The `app_log_timestamp_idx` index serves both the
newest-first read and the age-purge `WHERE timestamp < ?`. No payload, no ciphertext, no decrypt:
this table never touches `CryptoBox`.

Plaintext at rest is correct here because every column is metadata (the same posture as
`source_app_name` and the existing os.log lines). SQLCipher (feature-10) encrypts `app_log` for
free when it lands, since it is the same DB.

**Migration-applied trail.** `DatabaseMigrator` does not surface "what I just ran", so
`ClipStore` diffs the applied identifier set across `migrate()` and exposes the result as
`appliedMigrationsThisLaunch: [String]` (registration order, empty on a no-op launch).
`AppDelegate` logs one `.info` `Database migrated (vN)` per newly-applied identifier.

## Retention and the level floor

Both retention and the recorded level floor are build-keyed and read from the injected policy,
never from `#if DEBUG` inside the store. The only place the build is consulted is
`LogRetentionPolicy.current`, used by the app; tests pass `.debug` / `.release` explicitly, so
the floor and ring-buffer behave identically regardless of how the test process was compiled.

| Policy | maxEntries | maxAge | minLevel | Effect |
|---|---|---|---|---|
| `.debug` | ~2,000 | 90 days | `.debug` | DEBUG builds: record every level, including the verbose `.debug` tier. |
| `.release` | ~500 | 30 days | `.info` | RELEASE builds: a `.debug` entry is dropped at write, never persisted; the `.opened` notice click-trail and routine skips do not survive. |

**The floor is enforced at WRITE, before the INSERT.** `append(_:)` opens with
`guard policy.allows(entry.level) else { return }`, where `allows(level) == (level >= minLevel)`.
A below-floor entry is never inserted, so a level filter in ui-19 can never surface something the
build chose not to record.

**Retention is a count + age ring-buffer**, run by `purge(now:)` on the existing purge cadence:
`AppDelegate` calls it next to the `ClipStore` purge in the per-capture commit hook and on panel
open. `purge` first deletes entries older than `maxAge`, then trims to the `maxEntries` newest.
`now` is passed in so the age test is deterministic (the injected-clock pattern); the method is
non-throwing and degrades a GRDB error to a type-only os.Logger line.

## The two ingress paths

Two paths feed the store. App actions go through the injected `AppLog` shim; notice transitions
go through `NoticeCenter.onLog`. Both produce a `LogEntry` and call `LogStore.append`, which
applies the floor and the INSERT. The shim keeps the capture/watcher/VM from importing the
store, mirroring how `ScreenRecordingDetector` and `PIITagging` are injected.

```mermaid
flowchart TD
    subgraph AppActions["App-action sources"]
        direction TB
        Cap[CaptureCoordinator]
        Watch[ScreenshotWatcher]
        VM[HistoryPanelViewModel]
        Del[AppDelegate]
        Cap ~~~ Watch ~~~ VM ~~~ Del
    end

    subgraph Notices["Notice engine"]
        direction TB
        Center["NoticeCenter.onLog"]
    end

    AppActions -->|"LogMessage builders"| Shim["AppLog shim · source: .app"]
    Center -->|"NoticeLogEvent"| Make["LogStore.makeEntry · source: .notice"]
    Shim --> Append["LogStore.append(entry)"]
    Make --> Append
    Append -->|"level >= policy.minLevel"| DB[(app_log)]
    DB --> Read["recent / export / purge / clear"]
    Read --> View["ui-19 Settings ▸ Logs view (shipped)"]
```

**App actions (the `AppLog` shim).** `AppDelegate.bootstrap` builds
`AppLog { entry in Task { await logStore.append(entry) } }` and injects it into the coordinator,
the watcher, and the panel view-model. The shim's `log/debug/info/warning/error` methods stamp a
`LogEntry(source: .app)` and hand it to a fire-and-forget sink, so a log write never awaits a
disk write on the caller's path (a capture, paste, or keystroke).

**Notices (the `onLog` seam).** `NoticeCenter.onLog: ((NoticeLogEvent) -> Void)?` fires one
event per post, transition, and action. `AppDelegate` wires it to
`LogStore.makeEntry(for:now:)` and appends in a `Task`. The entry is STAMPED SYNCHRONOUSLY at
emit time (onLog runs on the main actor in post order), so near-simultaneous transitions keep
their order even though each append rides its own Task. feature-16 replaced feature-15's
content-free `os.Logger` stub on this seam with the store; `NoticeCenter` still does not import
`LogStore` (the seam stays a value-typed closure).

## The `onLog → LogEntry` mapping

`LogStore` maps each of the eight `NoticeTransition` cases. `kind = event.notice.kind`;
`noticeID = event.notice.id` (the stable per-notice id ui-19 threads on); `action` = the token
inside `.action(...)`; `level` and `message` come from `logLevel(for:)` and
`logMessage(for:)`. A `.posted` / `.reTriggered` takes the fired condition's own weight (a failed
capture or lost folder is action-needed); the `.opened` click-trail is `.debug`; every other
transition is `.info`.

| Transition | kind | level | message (metadata only) |
|---|---|---|---|
| `.posted` (folder loss) | `watchedFolderAccessLost` | `.warning` | `Watched folder \(name) access lost` |
| `.posted` (oversize) | `oversizedImageSkipped` | `.info` | `Image skipped: over \(formatBytes(limit)) cap` (+ ` from \(app)` when known) |
| `.posted` (capture fail) | `clipboardCaptureFailed` | `.error` | `Capture failed: \(reason.rawValue)` (`storeWrite` / `unreadable`) |
| `.reTriggered` | any | as `.posted` | `Re-triggered: ` + the posted message |
| `.opened` | any | `.debug` | `Opened notice: \(kind.rawValue)` |
| `.snoozed` | any | `.info` | `Snoozed notice: \(kind.rawValue)` |
| `.closed` | any | `.info` | `Closed notice: \(kind.rawValue)` |
| `.suppressed` | advisory | `.info` | `Muted notice (don't show again): \(kind.rawValue)` |
| `.resolved` | any | `.info` | `Resolved notice: \(kind.rawValue)` |
| `.action(.stopWatchingFolder)` | folder | `.info` | `Stopped watching \(name)` |
| `.action(.grantFolderAccess)` | folder | `.info` | `Granted access to \(name)` |
| `.action(.disableFolderWatching)` | folder | `.info` | `Turned off folder watching` |
| `.action(.disableCapture)` | image | `.info` | `Disabled clipboard image capture` |
| `.action(.raiseLimit)` | image | `.info` | `Opened settings to raise the image cap` |
| `.action(.suppressAdvisory)` | image | `.info` | `Muted notice (don't show again): \(kind.rawValue)` |
| `.action(.later)` | any | `.info` | `Snoozed notice: \(kind.rawValue)` |
| `.action(.dismiss)` | any | `.info` | `Closed notice: \(kind.rawValue)` |

The folder name, the cap bytes, and the reason token are read from the notice's `detail`
(`watchedFolderAccessLost`, `oversizedImage`, `captureFailed`). A consequence of the RELEASE
floor: the `.opened` click-trail (`.debug`) is dropped in RELEASE, so the persisted notice trail
is post / re-trigger → snooze / close / suppress / resolve / action. The open events survive
only in DEBUG, which is intentional (a developer nicety, not a security event).

Every interpolated value is an enum case name, a folder display name, a cap-byte integer, or a
fixed reason token. There is no path from `NoticeLogEvent` to clipboard bytes: the event carries
a `UserNotice`, which has no content field by construction.

## App-action message catalog

App lines (`source: .app`) are built by the pure `LogMessage` builders and `AppSettings`. The
categories reuse the existing os.Logger strings (`capture`, `folder-access`, `maintenance`) and
add `paste`, `security`, `settings`, `lifecycle`.

| Category | Site | Level | Message format |
|---|---|---|---|
| `capture` | `CaptureCoordinator` commit (`LogMessage.stored`) | `.info` | text/code/link/other: `Copied \(byteSize) bytes from \(app) · \(primaryType.rawValue)`; file: `Copied file from \(app) · \(fileName)`; image: `Captured image from \(app) · \(formatBytes(byteSize)) · \(ext)` |
| `capture` | `CaptureCoordinator.noteSkip` (`LogMessage.skip`) | `.info` | `Skipped copy from \(app) · concealed marker` / `· source on deny list` / `· pasteboard access denied`; `Skipped image from \(app) · clipboard image capture off`; `Skipped image · over \(cap) cap`; `Skipped text · over \(cap) cap` |
| `capture` | routine skips (dedupe, empty, transient/auto-generated marker, classifier drop) | `.debug` | `Ignored copy from \(app) · \(reason.rawValue)` (dropped under the RELEASE floor) |
| `folder-access` | `ScreenshotWatcher.ingest` of a new file | `.info` | `Detected new screenshot \(fileName) in \(folder.displayName)` |
| `paste` | `AppDelegate.paste` (`LogMessage.paste`) | `.info` | non-concealed: `Pasted to \(targetApp) · \(byteCount) bytes`; concealed: `Pasted a credential to \(targetApp)` (NO byte count) |
| `paste` | `AppDelegate.copy` (`LogMessage.copyToClipboard`) | `.info` | non-concealed: `Copied to clipboard · \(byteCount) bytes`; concealed: `Copied a credential to clipboard` |
| `security` | `HistoryPanelViewModel` reveal success | `.info` | `Revealed a credential` |
| `security` | `AppDelegate` lock | `.warning` / `.info` | `Locked (panic ⌃⌥⌘L)` (warning) / `Locked (Lock Now)` / `Locked (idle Nm)` |
| `security` | `AppDelegate` unlock success | `.info` | `Unlocked` (the gate is `deviceOwnerAuthentication`; `LAContext` does not reliably report Touch ID vs password, so the line stays honest) |
| `security` | `AppDelegate.bootstrap` key unwrap | `.info` | `Master key unwrapped (Secure Enclave)` / `Master key unwrapped (software)` (which store, never the key) |
| `security` | recording-state observer | `.info` | `Recording mask engaged` / `Recording mask cleared` |
| `settings` | `AppDelegate.update(settings:)` (`changeMessages`) | `.info` | one `Setting changed: …` line per changed field (see below) |
| `lifecycle` | `AppDelegate.bootstrap` launch | `.info` | `Launched \(versionLine)` (` · debug` appended in DEBUG) |
| `lifecycle` | `AppDelegate.bootstrap`, DEBUG only | `.debug` | `Debug flags: screen-capture opt-in \(ON/off), pasteboard-privacy preview \(ON/off)` |
| `maintenance` | `AppDelegate` purge | `.info` | `Purged \(count) expired clips (TTL)` (only when `count > 0`) |
| `maintenance` | `AppDelegate.bootstrap` migration trail | `.info` | `Database migrated (\(id))` per newly-applied migration |

**Every settings change from one place.** `AppDelegate.update(settings:)` is the single persist
choke point (the only caller of `settingsStore.save`, and the Settings window / popover writes
plus `NoticeCenter.mutate` all funnel through it). It calls
`AppSettings.changeMessages(since:)`, a pure Core function that walks every field and returns one
metadata-only `Setting changed: …` line per field that differs (a history-limit change, a cap
change, a TTL change per category, deny-list / synced-category counts, watched-folder names, the
polling rates, and every Bool / enum toggle). Adding a field without adding it here is caught by
the "every field" diff test. The launch hydration sets `self.settings` directly, not through
`update(settings:)`, so it emits nothing; only real user changes log. `suppressedNotices` is
deliberately not reported here (the suppress action is already recorded through the notice trail,
so emitting it again would double the entry).

**The DEBUG flags line** records which security escape hatches are live in a debug session: the
only `#if DEBUG` capture-protection opt-in (`ScreenCapturePolicy.allowsCaptureOfProtectedWindows`)
and the Apple pasteboard-privacy developer preview (`EnablePasteboardPrivacyDeveloperPreview`,
CLAUDE.md §5). It is `.debug`-level and `#if DEBUG`-guarded, so it never reaches a release build;
it is the place a future hatch must be added.

## Security: metadata only, never content

This is the release-blocker for the subsystem. Stated exactly:

- **A capture/paste line may carry, and only carry:** the source/target app DISPLAY NAME, the
  `PrimaryType` (an enum case name), the BYTE SIZE (an integer length), and for file copies the
  FILENAME(S). Nothing else.
- **What is NEVER read for a log line:** the payload bytes, the decrypted text, the preview
  snippet, the image bytes, the OCR text, the pasted plaintext. The capture line is built from
  the `ClipItem`'s metadata fields and `sourceAppName`, never from the `text` local or a
  `ContentRef` payload. The paste line is built from the target app name and the `PasteRequest`'s
  byte counts / `concealed` flag, never from `request.plainText` or the format data.
- **The capture line names the SHAPE of a copy, never the payload.** `Copied 4 bytes from VS Code
  · text` discloses the same metadata the history list already shows; the payload stays encrypted
  in `payloads`.
- **A credential paste carries no length.** A concealed paste names only the target app, with no
  byte count: capture carries the size because it needs it for the cap decision, a paste has no
  such need.
- **The notice path inherits the invariant for free.** `NoticeLogEvent` carries a `UserNotice`,
  which has no content field by construction; the mapping interpolates only enum cases and detail
  metadata.
- **The error path logs the error TYPE only.** Both `append` and `purge` degrade a GRDB error to
  a type-only os.Logger line, never the message, mirroring the existing `privacy:`-annotated
  os.Logger discipline.
- **The suppress guard is untouched.** Recording a `.suppressed` / `.snoozed` / action transition
  is not suppression; `LogStore` never reads or writes `suppressedNotices`, so a
  permission/action-needed notice can never be silenced by anything here.

The no-content invariant is pinned by unit tests that capture a `ghp_…`-shaped credential and a
concealed paste, then assert the persisted message strings contain neither the token nor a length
for the paste, and that the JSON export round-trips with no secret substring.

## Public surface and consumers

`LogStore`'s public methods are the seam ui-19 consumes:

- `append(_ entry: LogEntry)` / `append(_ event: NoticeLogEvent)`: the two ingress points.
- `recent(limit:source:minLevel:)`: newest-first reads; the optional filters back ui-19's
  source and level filters off one query. A level filter can never drop below the build floor
  because nothing below it was written.
- `purge(now:)`: the ring-buffer, called on the existing purge cadence.
- `clear()`: ui-19's "Clear all"; empties the table and does NOT re-add a "cleared" entry.
- `export()`: ui-19's "Export…"; pretty-printed, sorted-keys, ISO-8601 JSON of the recent
  entries. Metadata only by construction, so there is nothing to mask.

The seam is also formalized as the `LogReading` protocol (`recent` / `clear` / `export`), which
`LogStore` satisfies with an empty extension, so ui-19's view model can inject a fake store in
tests. ui-19 (shipped) consumes it: a newest-first Timeline with the level/source filter and
search, a per-notice lifecycle pill, and the Clear/Export controls. It builds no store; it reads
`recent`, calls `clear`/`export`. The full view is documented in "Settings ▸ Logs view (ui-19)"
below. feature-14 (move-to-secure) will emit one `AppLog` line (`Reclassified a clip to Secret`)
through the same shim when it lands.

## Settings ▸ Logs view (ui-19)

ui-19 is the read surface for this store: a `Logs` section in Settings (the seventh sidebar item,
appended LAST) that renders the `app_log` table newest-first as a Timeline. It builds no store and
changes no engine. The split is the usual one: a headless `@MainActor LogsViewModel` (the
unit-testable seam) owns the load, the filters, and the grouping; a dumb `LogsTab` renders
published state and forwards taps. The view never decrypts, never reads a `ContentRef`, and renders
only `LogEntry` fields and `UserNotice` metadata, so the window holds no clipboard content and keeps
the default `sharingType` (no screen-capture exclusion).

```mermaid
flowchart TD
    Store["LogStore (LogReading)"] -->|"recent(limit: policy.maxEntries)"| VM["LogsViewModel"]
    Live["NoticeCenter.inbox snapshot"] --> VM
    VM -->|"filter (level / source / search)"| Filtered["filtered [LogEntry]"]
    Filtered -->|"buildTimeline, group by noticeID"| Items["[LogTimelineItem]"]
    Items --> AppRow["AppLogRow (one line)"]
    Items --> NoticeRow["NoticeThreadRow (interactive card)"]
    NoticeRow -->|"enabled tap -> dispatch live notice"| Dispatch["onNoticeAction -> handleNoticeAction"]
    Dispatch --> VM
```

**The wiring.** `AppDelegate.makeLogsViewModel()` builds the view model over the app's real
`LogStore` (as `LogReading`), a `live: { noticeCenter.inbox }` snapshot, the `onNoticeAction:
handleNoticeAction` dispatch closure, and `policy: .current`. It returns nil before bootstrap;
`SettingsView` shows a `ContentUnavailableView` placeholder in that case (Settings only opens after
bootstrap, so in practice it is non-nil). `SettingsSection.logs` is appended LAST so the persisted
`@AppStorage("settings.selectedSection")` raw values for the existing six sections never shift.

**The load and the filters.** `onAppear` runs one `load()` that reads `recent(limit:
policy.maxEntries)` (newest-first, already floored at the build level) into `@Published entries`;
`loadTask` is internal so tests await it instead of sleeping. The three filters are client-side over
that one load (`filter(_:level:source:search:)`): the dataset is bounded, so composing them in
memory beats a re-query per keystroke. The level filter only narrows UP and nothing below
`policy.minLevel` was ever written, so it can never surface a sub-floor row; the Debug segment is
offered only when `showsDebugLevel` (`policy.minLevel == .debug`, DEBUG builds). Search is a
case-insensitive substring over the metadata `message` and `category`.

**App rows vs notice rows.** `buildTimeline(from:live:)` decides each item by `entry.source`. An
`.app` row becomes a one-line `LogTimelineItem.app` (timestamp, level badge, category, message). The
`.notice` rows for one notice collapse into a single `LogTimelineItem.notice(NoticeThread)`,
positioned at that notice's newest row. Grouping keys on `threadKey(for:)`, which is
`entry.noticeID ?? entry.id.uuidString`: feature-16's stable `notice_id` column means two folders
with the same display name still thread apart, with no message parsing (the id-fallback is defensive,
so a malformed row threads as its own singleton rather than merging unrelated rows).

**The four-state pill.** `NoticeThread.pill` (`NoticeLogPill`: `.active` / `.snoozed` / `.closed` /
`.resolved`) is the newest recorded transition, derived in `pill(for:)`. `.resolved` is deliberately
NOT a live `NoticeLifecycleState` (a resolved notice is removed from the live center), which is
exactly why the pill reads the log, not any live state. Because `app_log` stores the message and not
a transition token, the derivation reads the newest entry's `action` first and falls back to the
exact message prefixes `LogStore.logMessage` emits:

| Newest transition | Pill |
|---|---|
| `.action(.later)` or a `Snoozed notice:` message | `.snoozed` |
| `.action(.dismiss)` or a `Closed notice:` message | `.closed` |
| a `Resolved notice:` or `Muted notice` message | `.resolved` |
| posted / re-triggered / opened / any functional action that leaves it live | `.active` |

**Interactive but honest (the ui-18 loop + the `actionState` overlay).** A notice row reuses ui-18's
`NoticeActionButtons` `ForEach(notice.actions)` loop and its role→style map verbatim. ui-19 added one
seam to that view: an `actionState: (NoticeAction) -> NoticeActionState` closure that DEFAULTS to
`.enabled`, so the live popover card and panel banner render exactly as ui-18 shipped. The Logs feed
it `LogsViewModel.state(for:in:)` per descriptor:

| State | When | Render |
|---|---|---|
| `.used(label:at:)` | the thread already records this action (`thread.used[action]`) | disabled, a check + the `noticeActionPastTenseLabel` ("You stopped watching") + the time |
| `.enabled` | a live notice is matched AND the pill is `.active` or `.snoozed`, and the action is unused | dispatches the LIVE notice |
| `.notApplicable` | otherwise (resolved/closed, or no live notice) | dimmed (opacity 0.38) + disabled |

The `.enabled` branch is the only one that dispatches, and it is gated on `thread.liveNotice != nil`.
`makeThread` sets `liveNotice` from the `NoticeCenter` snapshot (`live.first { $0.id == key }`); a
historical thread with no live match gets a kind-only `reconstruct(kind:)` notice used ONLY for its
button list and icon, never for the row's message line (that always uses the stored metadata string)
and never for dispatch. So a still-Active folder notice can be granted or stopped straight from the
Logs (it acts on the real notice's detail/UUID, then `dispatch` reloads so the button flips to its
used state and the pill updates), while a reconstructed historical notice can never be acted on (its
synthesized folder UUID never reaches `handleNoticeAction`, the CLAUDE.md §6 dispatch invariant).

**Clear, Export, and the footer.** Clear all is a confirmation dialog, then `LogStore.clear()` and a
reload to the now-empty feed (the store adds no "cleared" marker). Export… is an `NSSavePanel` (it is
main-actor AppKit, so it lives in the view); the view model only supplies `LogStore.export()` bytes,
which are pretty-printed, sorted-keys, ISO-8601 JSON of the metadata-only rows, so there is nothing
to strip. The footer build chip (`DEBUG` / `RELEASE`) and the retention line both read the injected
`LogRetentionPolicy.current`: DEBUG renders "Keeping last 2,000 entries · 90 days · all levels",
RELEASE "Keeping last 500 entries · 30 days · Info and up", with no `#if DEBUG` in the view.

**Metadata only, restated for the view.** Every byte on screen and in the export is a `LogEntry`
field (no content field by construction) or `UserNotice` metadata (kind / detail names). There is no
code path from the Logs to clipboard bytes, the export is metadata only, and ui-19 never reads or
writes `suppressedNotices`: a `.suppressAdvisory` dispatched from the Logs flows through the same
`handleNoticeAction` → `NoticeCenter.suppress` guard that rejects a permission kind.

## Tests

The store tests ride the `ClipStore` test harness over a temp DB whose `dbQueue` already has the
`app_log` table from the v3 migration; a `RecordingAppLog` spy backs the instrumentation tests.
Coverage, security first: the no-content release blockers (a secret capture logs shape never
payload, a secret paste logs no payload and no size, the notice entry is metadata only, the
export is metadata only), the action-token round-trip for every case, the build-keyed level floor
(a `.debug` entry persists under `.debug` and is dropped under `.release`, both run regardless of
the test build because the policy is injected), the age + count ring-buffer under an injected
clock, the eight-transition mapping and the end-to-end notice trail through the center, and the
`changeMessages` "every field is covered" guard. The `AppDelegate` wiring is review-verified
(the logic lives in Core and is unit-tested).

ui-19's headless surface has its own coverage (`Tests/CopyNestUITests/`). `LogsViewModelTests`
pins the pure logic: the level/source/search filters (the level filter never drops below the build
floor), app rows passing through one-for-one, `.notice` rows collapsing into one thread by
`noticeID`, the four-state pill from the newest transition, the used-action overlay (disabled with
the past-tense label and time), the live-only dispatch gating (`.enabled` only when a live notice
is matched and Active/Snoozed, `.notApplicable` for a resolved/historical thread), the past-tense
label map, the build chip / retention strings from each policy, and the store-backed load / clear /
metadata-only export (over the same in-memory `ClipStore` harness, awaiting `loadTask` rather than
sleeping). `SettingsSectionTests` pins the enum-stability guard: `.logs` is `allCases.last`, the
first six raw values are unchanged, and the `rawValue` round-trips, so adding the section cannot
reset a persisted selection. The `LogsTab` render, the `NSSavePanel`, the confirm dialog, and a
live dispatch are verified by hand in the running app.

---
*Generated: 2026-06-27*
*Based: docs/plan/feature-16-notice-log-store-detailed.md, Sources/CopyNestCore/Logging/{LogLevel,LogEntry,LogRetentionPolicy,AppLog,LogMessage,LogStore}.swift, Sources/CopyNestCore/Storage/ClipStore.swift (v3 migration), Sources/CopyNestCore/Models/Settings.swift (changeMessages), Sources/CopyNestCore/Notifications/{NoticeAction,NoticeLifecycle,UserNotice}.swift, Sources/CopyNestCore/Capture/{CaptureCoordinator,ScreenshotWatcher}.swift, Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift, Sources/CopyNestApp/AppDelegate.swift*
*Prompt: Document feature-16 (the metadata-only activity log store) as shipped: type inventory, the app_log schema + v3 migration, build-keyed retention + level-floor-at-write, the two ingress paths (AppLog shim + onLog), the onLog→LogEntry mapping, the app-action message catalog, and the metadata-only security invariant.*

*Updated: 2026-06-27*
*Based: Sources/CopyNestUI/Settings/{LogsViewModel,LogsTab,SettingsView}.swift, Sources/CopyNestCore/Logging/{LogReading,LogEntry,LogStore}.swift, Sources/CopyNestUI/Notifications/UserNoticeView.swift (NoticeActionState + noticeActionPastTenseLabel), Sources/CopyNestApp/AppDelegate.swift (makeLogsViewModel), Tests/CopyNestUITests/{LogsViewModelTests,SettingsSectionTests}.swift, docs/plan/ui-19-settings-logs-detailed.md*
*Prompt: Document ui-19 (Settings ▸ Logs) as shipped: the Timeline layout, app-row vs notice-row, noticeID grouping + four-state pill, the reused ui-18 loop + the actionState overlay and live-dispatch gating, the level/source/search filter + build-floor rule, Clear/Export, the LogRetentionPolicy.current footer; add the notice_id column; flip ui-19 to shipped. Metadata-only throughout.*

*Updated: 2026-07-23*
*Based: Sources/CopyNestCore/Logging/{LogEntry,LogStore}.swift, Sources/CopyNestUI/Settings/LogsViewModel.swift, docs/plan/fix-07-logstore-deterministic-order.md*
*Prompt: Document fix-07 (deterministic newest-first ordering): the fetch-only LogEntry.rowid field, the shared LogStore.newestFirstOrder SQL constant (rowid DESC replacing the random id DESC tiebreak) covering both recent() and purge(), and the LogsViewModel isOlder comparator buildTimeline/newestEntry now share.*
