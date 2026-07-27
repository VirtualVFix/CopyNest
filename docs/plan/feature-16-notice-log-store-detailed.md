# Feature 16 · Notice + app log store: detailed implementation plan

**Track:** Feature  **Order:** 16  **Status:** Done (2026-06-27)  **Depends on:** feature-15 (DONE: the `onLog` seam + `NoticeLogEvent` + the eight `NoticeTransition` cases all ship at HEAD), feature-03 (the GRDB `@discardableResult -> [UUID]` purge/capacity that already returns counts), feature-08 (`.personalInfo` PrimaryType, shipped)
**Downstream:** ui-19 (Settings ▸ Logs reads `LogStore.recent`, calls `clear`/`export`), feature-10 (SQLCipher encrypts `app_log` for free since it shares the DB), feature-14 (move-to-secure will emit one `AppLog` line through the same shim when it lands)
**Companion to:** `docs/plan/feature-16-notice-log-store.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (`bfa5a5e`, suite **607** after feature-15 +
ui-18). It names the exact new types, the `app_log` table + additive migration, the
`onLog -> LogEntry` mapping for every transition, the app-action instrumentation map with exact
call sites and metadata-only message formats, the injection seams that keep it headless-testable,
and the TDD test order (security first). One sentence frames the design: **a metadata-only
`LogStore` over a new `app_log` table in the existing DB records the important app actions and
every notice transition as content-free `LogEntry` rows, fed by an injected `AppLog` shim (app
actions) and by `noticeCenter.onLog = { logStore.append }` (notices), with a build-keyed level
floor enforced at write and a count/age ring-buffer riding the existing purge cadence.** No
clipboard content ever reaches it, by construction.

## Scope boundary (read this before touching a file)

This plan is **the store + the instrumentation + the onLog wiring**. It deliberately stops short
of the Settings ▸ Logs view.

- **feature-16 (this plan) owns:** the four new Core types (`LogLevel`, `LogSource`, `LogEntry`,
  `LogRetentionPolicy`), the `LogStore` GRDB store + the `app_log` additive migration, the
  `AppLog`/`AppLogging` shim + its injection into the capture/watcher/security/settings/lifecycle
  paths, the `onLog -> LogEntry` mapping, a stable `NoticeAction.logToken` (so the `action` column
  and the JSON export are stable), the `AppSettings.changeMessages(since:)` diff, and the
  `AppDelegate` rewire that swaps feature-15's `os.Logger` stub for `logStore.append`.
- **ui-19 owns:** the `LogsTab` Timeline view, the level/source filter + search, the per-notice
  lifecycle pill and the interactive action buttons, the Clear/Export controls, the build-chip +
  retention footer. It consumes `LogStore.recent(...)`, `LogStore.clear()`, and
  `LogStore.export()`; it builds no store.
- **feature-15 already shipped** the `onLog` seam, `NoticeLogEvent`, and all eight
  `NoticeTransition` cases. feature-16 only maps and persists them; it changes no notice logic.

When in doubt about whether a change belongs here, ask: "does a Core unit test prove it without a
live view?" If no, it is probably ui-19.

## Overview: what exists at HEAD (and where the light plan is now stale)

Reading the shipped code changes a few of the light plan's assumptions. Stated up front so the
implementer does not rebuild what is already there:

| Light plan assumed | Shipped reality at HEAD | Consequence for feature-16 |
|---|---|---|
| "Wire through an injected sink closure (`onLog`)" as work to do | `NoticeCenter.onLog: ((NoticeLogEvent) -> Void)?` exists (`NoticeCenter.swift:26`) and fires on every post/transition/action; `AppDelegate` wires it to a content-free `os.Logger` line (`AppDelegate.swift:162-164`) | feature-16 **replaces that stub**, it does not add the seam |
| Notice events are post/snooze/dismiss/suppress/resolve + actions | `NoticeTransition` has **eight** cases incl. `.opened` and `.reTriggered` (`NoticeLifecycle.swift:33-42`); `noteOpened`/`noteAction` already emit them | the mapping table must cover **all eight** |
| "`Panic: history cleared` (`.warning`)" | `lockNow` LOCKS (hides panel, wipes the in-memory search index, forces re-auth); `ClipStore.deleteAll` has **no call sites** (its own comment says so, `ClipStore.swift:231`) | the security line is `Locked (panic ⌃⌥⌘L)` / `(Lock Now)` / `(idle)`; a true history-clear line is forward-declared for when Clear History is wired |
| "`Reclassified a row to Secret`" | feature-14 (move-to-secure) is **Planned, unshipped** | feature-16 defines the message format; feature-14 emits it later through `AppLog`. No call site today |
| New store change to return purge counts | `ClipStore.purgeExpired`/`enforceCapacity` already `@discardableResult -> [UUID]` (feature-03) | "Purged N expired clips" reads `purged.count` directly, no store change |
| A new observer on the settings publish path | `AppDelegate.update(settings:)` (`:93`) is already the single persist choke point (`settingsStore.save`); `NoticeCenter.mutate` and the Settings/popover writes all funnel through it | the one diff lives in `update(settings:)`, nothing else changes |
| `NoticeAction` is loggable | `NoticeAction` is `Sendable, Hashable` but **not** `String`-raw and **not** `Codable` (`NoticeAction.swift:13`) | feature-16 adds `NoticeAction.logToken` (+ `init?(logToken:)`) for the `action` column and the export |

Two facts the light plan got right and feature-16 keeps: plaintext at rest is fine (no entry is
sensitive; SQLCipher / feature-10 covers it for free since it is the same DB), and the suppress
guard is untouched (recording an action is not suppression).

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Logging/LogLevel.swift` **(new)** | `LogLevel` (`Comparable`, `String`-raw, `Codable`, `Sendable`) and `LogSource`. |
| `Sources/CopyNestCore/Logging/LogEntry.swift` **(new)** | `LogEntry` (`Sendable, Identifiable, Codable, Equatable`) + its custom `Codable` that encodes `action` via `logToken` and `kind` via its rawValue, so the DB and the export agree. |
| `Sources/CopyNestCore/Logging/LogRetentionPolicy.swift` **(new)** | `LogRetentionPolicy` with `.debug` / `.release` shapes and the `#if DEBUG` `.current`. |
| `Sources/CopyNestCore/Logging/LogStore.swift` **(new)** | The GRDB store: `append(_:)`, `append(_ event:)`, `recent(...)`, `purge(now:)`, `clear()`, `export()`, the private `logMessage(for:)` + `logLevel(for:)` mapping, the floor drop + count/age ring-buffer. Logger category `log`, error type only. |
| `Sources/CopyNestCore/Logging/AppLog.swift` **(new)** | `AppLogging` protocol (+ `debug/info/warning/error` extension), the `AppLog` forwarder, `NoopAppLog`, and (in the test target) the recording spy. |
| `Sources/CopyNestCore/Notifications/NoticeAction.swift` | Add `var logToken: String` + `init?(logToken:)`. No case change. |
| `Sources/CopyNestCore/Models/Settings.swift` | Add `AppSettings.changeMessages(since old:) -> [String]`, the pure metadata-only field diff. |
| `Sources/CopyNestCore/Storage/ClipStore.swift` | Add the `v3` migration that creates `app_log` + its timestamp index (the existing single migrator keeps owning the schema), and capture which migrations newly applied this launch so `AppDelegate` can log them. |
| `Sources/CopyNestCore/Capture/CaptureCoordinator.swift` | New defaulted `appLog: AppLogging? = nil`; emit the metadata-only stored line on a successful insert and the skip lines from `noteSkip`. |
| `Sources/CopyNestCore/Capture/ScreenshotWatcher.swift` | New defaulted `appLog: AppLogging? = nil`; emit "Detected new screenshot NAME in FOLDER" on ingest of a new file. |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | New defaulted `appLog: AppLogging? = nil`; emit "Revealed a credential (Touch ID)" on a successful reveal. |
| `Sources/CopyNestApp/AppDelegate.swift` | Construct `LogStore` with the build-keyed policy; build the `AppLog` and inject it into the coordinator/watcher/VM; replace the `onLog` stub with `{ event in Task { await logStore.append(event) } }`; emit the lifecycle (startup + version + DEBUG flags), security (lock/unlock/key-unwrap/reveal-callback), settings-diff, paste/copy, purge, and migration lines; ride the log purge on the existing purge cadence. |
| `Tests/CopyNestCoreTests/*` **(new + edits)** | Listed in the test plan. |

`MenuBarController`, the panel views, `HistoryQuery`, and `NoticeCenter` (beyond the wiring swap)
are untouched: the store reads/writes the shared `dbQueue`, and the seam to the center is the
existing `onLog`.

## 1. Exact type changes

### `LogLevel.swift` (new, Core)

```swift
import Foundation

/// Severity of a log entry. Comparable so the retention floor is a `>=` check
/// (`entry.level >= policy.minLevel`). String-raw + Codable so the DB column and the
/// JSON export are stable and human-readable, and an unknown future raw value decodes
/// to nil rather than crashing. `.debug` is the verbose tier (DEBUG builds only); the
/// other three map the codebase's existing os.Logger levels.
public enum LogLevel: String, Codable, Sendable, CaseIterable, Comparable {
    case debug
    case info
    case warning
    case error

    private var rank: Int {
        switch self {
        case .debug: return 0
        case .info: return 1
        case .warning: return 2
        case .error: return 3
        }
    }
    public static func < (lhs: LogLevel, rhs: LogLevel) -> Bool { lhs.rank < rhs.rank }
}

/// Whether an entry came from a notice transition (`.notice`) or a direct app action (`.app`).
/// ui-19's source filter reads this; the two append paths set it.
public enum LogSource: String, Codable, Sendable, CaseIterable {
    case notice
    case app
}
```

### `LogEntry.swift` (new, Core)

```swift
import Foundation

/// One metadata-only activity-log row. There is NO content field, by construction: a capture
/// line names the SHAPE of a copy (source app, type, byte size, filenames), never the payload.
/// `kind`/`action` are non-nil only for notice rows. Identifiable for ui-19's list; Codable for
/// export() (the action is encoded via its stable logToken, the kind via its rawValue, so the
/// JSON and the DB column never drift if the enums are refactored).
public struct LogEntry: Sendable, Identifiable, Equatable, Codable {
    public let id: UUID
    public let timestamp: Date
    public let level: LogLevel
    public let category: String          // "capture" / "paste" / "security" / "settings" / "lifecycle" / "maintenance" / "folder-access" / "notice"
    public let source: LogSource
    public let kind: NoticeKind?         // notice rows only
    public let action: NoticeAction?     // notice .action transitions only
    public let message: String           // metadata only, never content

    public init(id: UUID = UUID(), timestamp: Date, level: LogLevel, category: String,
                source: LogSource, kind: NoticeKind? = nil, action: NoticeAction? = nil,
                message: String) {
        self.id = id; self.timestamp = timestamp; self.level = level; self.category = category
        self.source = source; self.kind = kind; self.action = action; self.message = message
    }

    // Custom Codable: action <-> logToken string (NoticeAction is not String-raw), kind <-> rawValue.
    private enum CodingKeys: String, CodingKey {
        case id, timestamp, level, category, source, kind, action, message
    }
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        timestamp = try c.decode(Date.self, forKey: .timestamp)
        level = try c.decode(LogLevel.self, forKey: .level)
        category = try c.decode(String.self, forKey: .category)
        source = try c.decode(LogSource.self, forKey: .source)
        kind = try c.decodeIfPresent(NoticeKind.self, forKey: .kind)
        action = try c.decodeIfPresent(String.self, forKey: .action).flatMap(NoticeAction.init(logToken:))
        message = try c.decode(String.self, forKey: .message)
    }
    public func encode(to e: Encoder) throws {
        var c = e.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(timestamp, forKey: .timestamp)
        try c.encode(level, forKey: .level)
        try c.encode(category, forKey: .category)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(action?.logToken, forKey: .action)
        try c.encode(message, forKey: .message)
    }
}
```

**Row mapping (hand-rolled SQL, mirroring `ClipStore`):** the `app_log` columns map one-to-one.
`id` -> `id.uuidString`; `timestamp` -> `timestamp.timeIntervalSince1970`; `level` -> `level.rawValue`;
`category` -> `category`; `source` -> `source.rawValue`; `kind` -> `kind?.rawValue` (nullable);
`action` -> `action?.logToken` (nullable); `message` -> `message`. Reads parse each back with the
nullable columns going through `decodeIfPresent`-style optional reads, exactly the back-compat
discipline `AppSettings.init(from:)` and `ClipStore` already use.

### `NoticeAction.logToken` (added to `NoticeAction.swift`)

`NoticeAction` is not `String`-raw (it documents each case inline) and is not `Codable`, so the
`action` column and the export need a stable string token. Add it next to the enum, not as a
`rawValue`, so the dispatch contract is untouched:

```swift
public extension NoticeAction {
    /// Stable string token for the app_log `action` column and the JSON export. NOT the same as
    /// adding a rawValue (that would change the enum's shape); a hand-written map keeps the on-disk
    /// token stable even if a case is renamed. New cases MUST get a token here (the round-trip test
    /// over NoticeAction.allCases-equivalent fails otherwise).
    var logToken: String {
        switch self {
        case .raiseLimit: return "raiseLimit"
        case .disableCapture: return "disableCapture"
        case .suppressAdvisory: return "suppressAdvisory"
        case .later: return "later"
        case .dismiss: return "dismiss"
        case .grantFolderAccess: return "grantFolderAccess"
        case .stopWatchingFolder: return "stopWatchingFolder"
        case .disableFolderWatching: return "disableFolderWatching"
        }
    }
    init?(logToken: String) {
        switch logToken {
        case "raiseLimit": self = .raiseLimit
        case "disableCapture": self = .disableCapture
        case "suppressAdvisory": self = .suppressAdvisory
        case "later": self = .later
        case "dismiss": self = .dismiss
        case "grantFolderAccess": self = .grantFolderAccess
        case "stopWatchingFolder": self = .stopWatchingFolder
        case "disableFolderWatching": self = .disableFolderWatching
        default: return nil
        }
    }
}
```

### `LogRetentionPolicy.swift` (new, Core)

```swift
import Foundation

/// Build-keyed retention + level floor. INJECTED into LogStore (never read from #if DEBUG inside
/// the store), so the level-floor and ring-buffer tests run identically regardless of how the test
/// process was compiled. `.current` is the only place the build is consulted, and only the app uses
/// it; tests pass `.debug` / `.release` explicitly.
public struct LogRetentionPolicy: Sendable, Equatable {
    public let maxEntries: Int
    public let maxAge: TimeInterval
    public let minLevel: LogLevel

    public init(maxEntries: Int, maxAge: TimeInterval, minLevel: LogLevel) {
        self.maxEntries = maxEntries; self.maxAge = maxAge; self.minLevel = minLevel
    }

    /// DEBUG: keep ~2,000 entries / 90 days, record every level down to .debug.
    public static let debug = LogRetentionPolicy(maxEntries: 2_000, maxAge: 90 * 86_400, minLevel: .debug)
    /// RELEASE: keep ~500 / 30 days, floor at .info (a .debug entry is dropped at write, never persisted).
    public static let release = LogRetentionPolicy(maxEntries: 500, maxAge: 30 * 86_400, minLevel: .info)

    public static var current: LogRetentionPolicy {
        #if DEBUG
        return .debug
        #else
        return .release
        #endif
    }

    /// True if an entry at this level may be persisted under this policy. Enforced at WRITE.
    public func allows(_ level: LogLevel) -> Bool { level >= minLevel }
}
```

### `AppLog.swift` (new, Core)

The injectable seam for the app-action call sites, mirroring how `ScreenRecordingDetector` and
`PIITagging` are injected so the coordinator/watcher/VM stay headless-testable. It is a `Sendable`
forwarder, never the store itself, so Core stays decoupled.

```swift
import Foundation

/// The seam the app-action call sites write to. Injected (defaulted nil at each site, like
/// SearchIndexing/OCRExtracting), so a unit test passes a recording spy and the production app
/// passes an AppLog that forwards to the LogStore. Methods never throw and never block: a log write
/// must never fail or slow a capture/paste/keystroke.
public protocol AppLogging: Sendable {
    func log(_ level: LogLevel, category: String, _ message: String)
}

public extension AppLogging {
    func debug(_ category: String, _ message: String) { log(.debug, category: category, message) }
    func info(_ category: String, _ message: String) { log(.info, category: category, message) }
    func warning(_ category: String, _ message: String) { log(.warning, category: category, message) }
    func error(_ category: String, _ message: String) { log(.error, category: category, message) }
}

/// Stamps a metadata-only LogEntry(source: .app) and hands it to the sink. The sink is
/// fire-and-forget (the app wraps the async LogStore.append in a Task), so the caller never awaits a
/// disk write. `now` is injectable for deterministic timestamps in tests.
public struct AppLog: AppLogging {
    private let now: @Sendable () -> Date
    private let sink: @Sendable (LogEntry) -> Void
    public init(now: @escaping @Sendable () -> Date = Date.init,
                sink: @escaping @Sendable (LogEntry) -> Void) {
        self.now = now; self.sink = sink
    }
    public func log(_ level: LogLevel, category: String, _ message: String) {
        sink(LogEntry(timestamp: now(), level: level, category: category, source: .app, message: message))
    }
}

/// No-op for unwired call sites and for tests that don't assert logging.
public struct NoopAppLog: AppLogging {
    public init() {}
    public func log(_ level: LogLevel, category: String, _ message: String) {}
}
```

(The recording spy `RecordingAppLog` lives in the test target; see the test plan.)

### `LogStore.swift` (new, Core)

```swift
import Foundation
import GRDB
import os

public final class LogStore: Sendable {
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "log")
    private let dbQueue: DatabaseQueue
    private let policy: LogRetentionPolicy
    private let now: @Sendable () -> Date

    /// Shares the ClipStore queue (same prepareDatabase, and the SQLCipher key once feature-10
    /// lands). The app_log table is created by ClipStore's v3 migration, so the queue already has it.
    public init(dbQueue: DatabaseQueue, policy: LogRetentionPolicy, now: @escaping @Sendable () -> Date = Date.init) {
        self.dbQueue = dbQueue; self.policy = policy; self.now = now
    }
}
```

Append, the floor drop, the mapping, reads, purge, clear, export:

```swift
/// Append one entry. The LEVEL FLOOR drop happens HERE, before the INSERT: an entry below
/// policy.minLevel is never persisted (a .debug entry under RELEASE simply returns). Non-throwing:
/// a log write must never fail a capture/paste; any GRDB error degrades to a type-only os.Logger
/// line (never the message, in case a future caller is careless), mirroring SearchIndex.degrade.
public func append(_ entry: LogEntry) async {
    guard policy.allows(entry.level) else { return }
    do {
        try await dbQueue.write { db in
            try db.execute(sql: """
                INSERT INTO app_log (id, timestamp, level, category, source, kind, action, message)
                VALUES (?, ?, ?, ?, ?, ?, ?, ?)
                """, arguments: [
                    entry.id.uuidString, entry.timestamp.timeIntervalSince1970,
                    entry.level.rawValue, entry.category, entry.source.rawValue,
                    entry.kind?.rawValue, entry.action?.logToken, entry.message
                ])
        }
    } catch {
        Self.log.error("log append failed: \(String(describing: type(of: error)), privacy: .public)")
    }
}

/// Map a notice transition to a LogEntry (source: .notice) and append it. kind = event.notice.kind,
/// action = the token inside .action(...), message + level built from kind + transition + detail
/// metadata. The event's UserNotice is metadata only BY CONSTRUCTION (no content field), so this
/// can never carry content. The wiring is `noticeCenter.onLog = { e in Task { await store.append(e) } }`.
public func append(_ event: NoticeLogEvent) async {
    let entry = LogEntry(
        timestamp: now(),
        level: Self.logLevel(for: event),
        category: "notice",
        source: .notice,
        kind: event.notice.kind,
        action: Self.action(in: event.transition),
        message: Self.logMessage(for: event)
    )
    await append(entry)
}

/// Newest first. ui-19 reads this; the level/source filters are optional so the same query backs the
/// unfiltered feed and the filtered views. The level filter can never drop below the build floor
/// because nothing below the floor was ever written.
public func recent(limit: Int = 500, source: LogSource? = nil, minLevel: LogLevel? = nil) async -> [LogEntry] {
    (try? await dbQueue.read { db in
        // bind source/minLevel; ORDER BY timestamp DESC, id DESC for a stable tiebreak; LIMIT.
        // map each Row -> LogEntry by hand (nullable kind/action via optional reads).
        try Self.fetch(db, limit: limit, source: source, minLevel: minLevel)
    }) ?? []
}

/// The ring-buffer, run on the existing purge cadence (capture commit + panel open). Deletes
/// entries older than maxAge, then trims to maxEntries newest. `now` is passed in so the age test
/// is deterministic (fix-03's injected-clock pattern). Non-throwing.
public func purge(now: Date) async {
    do {
        try await dbQueue.write { db in
            try db.execute(sql: "DELETE FROM app_log WHERE timestamp < ?",
                           arguments: [now.timeIntervalSince1970 - policy.maxAge])
            try db.execute(sql: """
                DELETE FROM app_log WHERE id NOT IN
                    (SELECT id FROM app_log ORDER BY timestamp DESC, id DESC LIMIT ?)
                """, arguments: [policy.maxEntries])
        }
    } catch {
        Self.log.error("log purge failed: \(String(describing: type(of: error)), privacy: .public)")
    }
}

/// ui-19's "Clear all". Empties the table; does NOT re-add a "cleared" entry (the test pins empty).
public func clear() async {
    try? await dbQueue.write { db in try db.execute(sql: "DELETE FROM app_log") }
}

/// ui-19's "Export…": pretty-printed JSON of the recent entries, newest first. Metadata only BY
/// CONSTRUCTION (LogEntry has no content field), so there is nothing to mask. Returns Data the save
/// panel writes.
public func export() async -> Data {
    let entries = await recent(limit: policy.maxEntries)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.dateEncodingStrategy = .iso8601
    return (try? encoder.encode(entries)) ?? Data("[]".utf8)
}
```

The two private mapping statics (`logLevel(for:)`, `logMessage(for:)`, `action(in:)`) are detailed
in §3 and unit-tested directly.

**Why a `final class Sendable`, not an actor:** `ClipStore` is also a `final class` (GRDB's
`DatabaseQueue` serializes its own access and is `Sendable`); matching it keeps the store family
consistent and lets `onLog`'s synchronous closure wrap `append` in a `Task` exactly as the feature-15
stub does today.

## 2. The `app_log` GRDB table + additive migration

The table lives in the **same DB** as `items`/`payloads`, created by an additive `v3` migration in
`ClipStore`'s existing single migrator (`ClipStore.swift:26-69`). Keeping all schema in one migrator
is the established discipline (`HistoryQuery` and the future `LogStore` read the shared queue but do
not own migrations), and a single migrator avoids two migrators racing on first launch.

```swift
// v3: the metadata-only activity log (feature-16). Same DB as items/payloads, so SQLCipher
// (feature-10) encrypts it for free when it lands; until then plaintext at rest is fine because
// every column is metadata (kind/action/level/category + a content-free message), the same posture
// as source_app_name and the os.log lines.
migrator.registerMigration("v3") { db in
    try db.create(table: "app_log") { t in
        t.column("id", .text).primaryKey()
        t.column("timestamp", .double).notNull()
        t.column("level", .text).notNull()
        t.column("category", .text).notNull()
        t.column("source", .text).notNull()
        t.column("kind", .text)        // nullable: notice rows only
        t.column("action", .text)      // nullable: notice .action transitions only
        t.column("message", .text).notNull()
    }
    // Newest-first reads and the age purge both order/filter by timestamp.
    try db.create(index: "app_log_timestamp_idx", on: "app_log", columns: ["timestamp"])
}
```

**Column / type / nullability:**

| Column | Type | Null? | Source |
|---|---|---|---|
| `id` | TEXT (PK) | no | `LogEntry.id.uuidString` |
| `timestamp` | DOUBLE | no | `timeIntervalSince1970` |
| `level` | TEXT | no | `LogLevel.rawValue` |
| `category` | TEXT | no | the os.Logger category string |
| `source` | TEXT | no | `LogSource.rawValue` |
| `kind` | TEXT | yes | `NoticeKind.rawValue` (notice rows) |
| `action` | TEXT | yes | `NoticeAction.logToken` (action transitions) |
| `message` | TEXT | no | metadata-only string |

Writes are append-only (`INSERT`), reads are newest-first (`ORDER BY timestamp DESC, id DESC`). The
`app_log_timestamp_idx` index serves both the newest-first read and the age-purge `WHERE timestamp <
?`. No payload, no ciphertext, no decrypt: this table never touches `CryptoBox`.

**Migration-applied logging.** Capture which identifiers actually ran this launch so `AppDelegate`
can emit a one-line "Database migrated (vN)". `DatabaseMigrator` does not surface "what I just ran",
so record it inside `migrate()`:

```swift
public private(set) var appliedMigrationsThisLaunch: [String] = []
private func migrate() throws {
    // ...register v1/v2/v3...
    let before = try dbQueue.read { try Set(migrator.appliedIdentifiers($0)) }
    try migrator.migrate(dbQueue)
    let after = try dbQueue.read { try migrator.appliedIdentifiers($0) }   // ordered
    appliedMigrationsThisLaunch = after.filter { !before.contains($0) }
}
```

`AppDelegate` reads `store.appliedMigrationsThisLaunch` after construction and logs one `.info`
"Database migrated (\(id))" per newly-applied identifier (skips an empty list on a no-op launch).

## 3. The `onLog -> LogEntry` mapping

`LogStore.append(_ event: NoticeLogEvent)` maps each of the eight transitions. `kind =
event.notice.kind`; `action = the token inside .action(...)`; `level` and `message` come from the two
statics below. Everything is metadata only: the `UserNotice` has no content field (re-pinned in §5),
its `detail` carries only a folder UUID + display name, a cap-byte count, a source-app display name,
and a fixed `CaptureFailureReason` token, and the `kind`/`action` are enums.

```swift
static func action(in transition: NoticeTransition) -> NoticeAction? {
    if case .action(let a) = transition { return a }
    return nil
}

static func logLevel(for event: NoticeLogEvent) -> LogLevel {
    switch event.transition {
    case .opened:
        return .debug                                  // click trail; DEBUG-only in RELEASE
    case .posted, .reTriggered:
        // The fired condition's own weight: a failed capture / lost folder is action-needed.
        switch event.notice.kind {
        case .clipboardCaptureFailed: return .error
        case .watchedFolderAccessLost: return .warning
        case .oversizedImageSkipped: return .info
        }
    default:
        return .info                                   // snooze/close/suppress/resolve/action
    }
}
```

**The full table (every `NoticeTransition` -> `LogEntry`):**

| Transition | kind example | level | category | message (metadata only) |
|---|---|---|---|---|
| `.posted` (folder loss) | `watchedFolderAccessLost` | `.warning` | `notice` | `Watched folder \(folderDisplayName) access lost` |
| `.posted` (oversize) | `oversizedImageSkipped` | `.info` | `notice` | `Image skipped: over \(formatBytes(limitBytes)) cap` (+ ` from \(sourceApp)` when known) |
| `.posted` (capture fail) | `clipboardCaptureFailed` | `.error` | `notice` | `Capture failed: \(reason)` (`storeWrite` / `unreadable`) |
| `.reTriggered` | any | as `.posted` | `notice` | `Re-triggered: ` + the posted message |
| `.opened` | any | `.debug` | `notice` | `Opened notice: \(kind.rawValue)` |
| `.snoozed` | any | `.info` | `notice` | `Snoozed notice: \(kind.rawValue)` |
| `.closed` | any | `.info` | `notice` | `Closed notice: \(kind.rawValue)` |
| `.suppressed` | advisory only | `.info` | `notice` | `Muted notice (don't show again): \(kind.rawValue)` |
| `.resolved` | any | `.info` | `notice` | `Resolved notice: \(kind.rawValue)` (e.g. folder readable again) |
| `.action(.stopWatchingFolder)` | folder | `.info` | `notice` | `Stopped watching \(folderDisplayName)` |
| `.action(.grantFolderAccess)` | folder | `.info` | `notice` | `Granted access to \(folderDisplayName)` |
| `.action(.disableFolderWatching)` | folder | `.info` | `notice` | `Turned off folder watching` |
| `.action(.disableCapture)` | image | `.info` | `notice` | `Disabled clipboard image capture` |
| `.action(.raiseLimit)` | image | `.info` | `notice` | `Opened settings to raise the image cap` |
| `.action(.suppressAdvisory)` | image | `.info` | `notice` | `Muted notice (don't show again): \(kind.rawValue)` |

The folder display name is read from `detail.watchedFolderAccessLost`, the cap from
`detail.oversizedImage`, the reason from `detail.captureFailed`. `formatBytes` reuses the
`ByteCountFormatter` style `UserNotice.message` already uses. A consequence of the floor: in RELEASE
the `.opened` click trail (`.debug`) is dropped, so the persisted notice trail is post/re-trigger →
snooze/close/suppress/resolve/action; the open events survive only in DEBUG. That is intentional (the
open trail is a developer nicety, not a security event).

**No content can appear:** every interpolated value is a `kind` rawValue, a folder UUID's display
name, a cap-byte integer, a source-app display name, or a fixed reason token. There is no path from
`NoticeLogEvent` to clipboard bytes, and the no-content test (#4) asserts it by posting a folder-loss
+ an oversize and checking the persisted message strings.

## 4. The app-action instrumentation map

Each source from the light plan's step 4, with the exact call site and the metadata-only message
format. All app lines are `source: .app`. Categories reuse the existing os.Logger category strings
(`capture`, `folder-access`, `maintenance`) and add `paste`, `security`, `settings`, `lifecycle`.

### Clipboard I/O — capture (`CaptureCoordinator.handle`, `CaptureCoordinator.swift`)

Inject `appLog: AppLogging? = nil` (after `ocr:`, before `onSkip:`; every existing call site keeps
compiling). The coordinator already has `sourceAppName` as a `handle` parameter and `item` in the
success branch, so the lines are built from metadata in scope, never from `text`/payload.

- **Stored line**, success branch (`:302`, right where `onCapture?()` fires):
  - text/code/link/other: `.info` `Copied \(item.byteSize) bytes from \(sourceAppName ?? "an app") · \(item.primaryType.rawValue)` -> `Copied 4 bytes from VS Code · text`
  - file(s): `.info` `Copied \(fileCount) files from \(app) · \(joinedFileNames)` -> `Copied 2 files from Finder · report.pdf, notes.txt` (filenames are metadata; `item.fileName` + the file-URL refs)
  - image (clipboard): `.info` `Captured image from \(app) · \(formatBytes(item.byteSize)) · \(ext)` -> `Captured image from Shottr · 240 KB · png`
- **Skip lines**, from `noteSkip` (thread `sourceAppName` to it so the line can name the app; today
  `noteSkip(reason, types)` has only the UTI list, so widen it to
  `noteSkip(_ reason, _ types, app:)` or emit at each `noteSkip` call site where `sourceAppName` is in
  scope):
  - `.concealedMarker` -> `.debug`? No: a concealed skip is a notable security observation -> `.info` `Skipped copy from \(app) · concealed marker`
  - `.deniedSource` -> `.info` `Skipped copy from \(app) · source on deny list`
  - `.accessDenied` -> `.info` `Skipped copy from \(app) · pasteboard access denied`
  - `.clipboardImageDisabled` -> `.info` `Skipped image from \(app) · clipboard image capture off`
  - `.oversizedImage` -> `.info` `Skipped image · over \(formatBytes(maxImageBytes)) cap` (the notice also fires; the AppLog line is the non-notice trail)
  - `.oversizedText` -> `.info` `Skipped text · over \(formatBytes(maxInlineTextBytes)) cap`
  - `.transientMarker` / `.autoGeneratedMarker` / `.empty` / `.classifierDrop` / `.duplicate` -> `.debug` `Ignored copy from \(app) · \(reason.rawValue)` (the noisy paths; dropped under the RELEASE floor)
- **Capture failure:** NOT re-logged here. A store-write / unreadable failure already posts a
  `clipboardCaptureFailed` notice (`AppDelegate.postCaptureFailureNotice`), which the `onLog` path
  records as `.error` (§3). Re-logging from the coordinator would double the entry. The coordinator's
  existing type-only `os.Logger` line stays for the system log.

The byte size of a credential capture is metadata (a length, the same metadata CLAUDE.md §6 and
design §7.7 permit); the no-content test pins that the token text never appears.

### Clipboard I/O — detection (`ScreenshotWatcher.ingest`, `ScreenshotWatcher.swift:225`)

Inject `appLog: AppLogging? = nil`. On a new file accepted for ingest (before/at the
`coordinator.handle` call, after the size check), emit `.info` `Detected new screenshot \(fileURL.lastPathComponent) in \(folder.displayName)` -> `Detected new screenshot image.png in ~/Desktop`. Uses the
file's last path component and the folder display name only, never the image bytes. A folder
screenshot therefore yields two lines: this detection line (watcher) + the coordinator's stored
"Captured image …" line.

### Clipboard I/O — paste / copy (`AppDelegate.paste` / `AppDelegate.copy`, `:656` / `:732`)

App-target instrumentation (the target app name + the `PasteRequest` are here). After a successful
`pasteCoordinator.paste` (result != failure path) / `copyToClipboard`:

- non-concealed: `.info` `Pasted to \(targetApp) · \(byteCount) bytes` where `targetApp =
  pasteCoordinator.capturedActiveApp?.localizedName ?? "an app"` and `byteCount` is the written
  bytes (`request.plainText?.utf8.count` or the formats' total) -> `Pasted text to VS Code · 4 bytes`
- concealed (credential): `.info` `Pasted a credential to \(targetApp)` — **no byte count** (a paste
  does not need to disclose a secret's length; we omit it where capture, which needs the size for the
  cap decision, carries it). category `paste`.
- copy-without-paste (ui-07): `.info` `Copied to clipboard · \(byteCount) bytes` / `Copied a credential to clipboard`.

### Retention / store (`AppDelegate`)

- **Purge:** `AppDelegate.purgeExpiredClips` (`:758`) and the capture cadence already have the purged
  id list. Emit `.info` `Purged \(purged.count) expired clips (TTL)` when `purged.count > 0` ->
  `Purged 12 expired clips (TTL)`. category `maintenance`.
- **Migration:** the `store.appliedMigrationsThisLaunch` loop (§2) -> `.info` `Database migrated (\(id))`.
- **Store-write failure:** covered by the notice path (`.error`, §3); no separate app line.

### Security (`AppDelegate` + the VM)

- **Lock:** `AppDelegate.lockNow(forceReauthOnNextOpen:)` (`:829`). The caller knows the trigger:
  - panic hotkey (`registerPanicLock`, `:308`) and menu Lock Now (`:280`) both call `lockNow()` (force=true)
    -> distinguish by adding a small `reason` parameter or two call-site lines: `.warning` `Locked (panic ⌃⌥⌘L)` for the hotkey, `.info` `Locked (Lock Now)` for the menu.
  - idle timer (`onIdleLock`, `:600`, force=false) -> `.info` `Locked (idle \(idleLockSeconds/60)m)` -> `Locked (idle 5m)`.
  - **Note (light-plan divergence):** `lockNow` does not clear history; it hides + wipes the in-memory
    index + forces re-auth. The light plan's "Panic: history cleared" maps to this lock event today. A
    true `Cleared history (N items)` `.warning` line is forward-declared for when Clear History wires
    `ClipStore.deleteAll`.
- **Unlock:** the VM's successful unlock fires `onUnlock` (`AppDelegate.swift:595`). Emit `.info`
  `Unlocked` there. (The gate uses `deviceOwnerAuthentication`, which is Touch ID or the Mac password;
  `LAContext` does not reliably report which, so the line says `Unlocked`, not `via Touch ID`, to stay
  honest. If a future signal distinguishes them, append it.) category `security`.
- **Reveal:** the VM's `revealTask` success (`HistoryPanelViewModel.swift:414`, after
  `revealedContent[id] = text`). Inject `appLog` into the VM and emit `.info` `Revealed a credential`
  — no content, no row id needed. category `security`.
- **Master key unwrap:** `bootstrap()` already logs the store type (`AppDelegate.swift:124`). Right
  after `keyStore.loadOrCreate()`, emit `.info` `Master key unwrapped (Secure Enclave)` when
  `keyStore is SecureEnclaveMasterKeyStore`, else `Master key unwrapped (software)`. Metadata only
  (which store, never the key). category `security`.
- **Recording mask:** when `ScreenRecordingDetector.isRecording` flips, emit `.info`
  `Recording mask engaged` / `Recording mask cleared` from the recording-state observer (the same
  observation that feeds `refreshMenuBarCount`). category `security`.
- **Move to secure (feature-14, unshipped):** the message format is `Reclassified a clip to Secret`;
  feature-14 emits it through `AppLog` when it lands. No call site today.

### Every settings change (`AppDelegate.update(settings:)`, `:93`)

The single persist choke point: `update(settings:)` is the only place that calls `settingsStore.save`,
and `NoticeCenter.mutate` + the Settings-window/popover writes all funnel through it. Add the diff:

```swift
func update(settings: AppSettings) {
    let previous = self.settings
    self.settings = settings
    settingsStore.save(settings)
    for message in settings.changeMessages(since: previous) {   // one line per changed field
        appLog?.info("settings", message)
    }
    // ...existing re-feed of poller/coordinator/watcher/login-item...
}
```

`AppSettings.changeMessages(since:)` is a pure Core function (unit-tested by toggling each field),
metadata only (settings hold no content):

| Field | Message format |
|---|---|
| `captureClipboardImages` | `Setting changed: Clipboard image capture \(on ? "on" : "off")` -> `Clipboard image capture off` |
| `maxItems` | `Setting changed: History limit \(old) to \(new)` -> `History limit 200 to 500` |
| `maxImageBytes` / `maxInlineTextBytes` | `Setting changed: Image cap \(formatBytes(old)) to \(formatBytes(new))` |
| `categoryTTLs[type]` | `Setting changed: \(type) TTL \(oldTTL) to \(newTTL)` (per changed category) |
| `deniedBundleIDs` | `Setting changed: Deny list \(added: +N / removed: -N)` (bundle ids are metadata; report counts, or the single added/removed id) |
| `watchedFolders` | `Setting changed: Watched folder added \(displayName)` / `removed \(displayName)` |
| `screenshotAutoCaptureEnabled` | `Setting changed: Screenshot folder watch \(on/off)` |
| every Bool toggle (autoPaste, requireTouchIDOnOpen, requireTouchIDForCredentials, maskWhileRecording, syncEnabled, launchAtLogin, previewPaneEnabled, inlineActions, quickStripMode, pasteOnSelect, captureAnimationEnabled, ocrImageText, showUpdateNotesOnLaunch) | `Setting changed: \(humanName) \(on/off)` |
| `idleLockSeconds` | `Setting changed: Idle lock \(old)s to \(new)s` |
| enums (rowDensity, typeIndicator) | `Setting changed: \(humanName) \(old) to \(new)` |
| `suppressedNotices` | not emitted here (the suppress action is recorded via the notice trail; emitting it again would double it) |

`changeMessages` walks every field, comparing `old` vs `new`, so no field is missed; adding a field
to `AppSettings` without adding it here is caught by the diff's "every field" test (#16). The launch
hydration (`self.settings = settingsStore.load()` and the `settings.launchAtLogin = loginItems.isEnabled`
reconcile) sets `self.settings` **directly**, not through `update(settings:)`, so it emits nothing —
only real user changes log.

### Lifecycle / startup (`AppDelegate.bootstrap`, `:111`)

After the menu and store are up (end of `bootstrap`, near `runUpdateNotesCheckAtLaunch`):

- `.info` `Launched \(versionLine)` -> `Launched Version 0.3.1 (build 412)`, where `versionLine`
  reuses `AboutCopy.versionLine(short:build:)` (App target imports CopyNestUI) or builds the same
  `Version X (build Y)` string. In a DEBUG build append ` · debug` -> `Launched Version 0.3.1 (build 412) · debug`. category `lifecycle`.
- **DEBUG only**, immediately after the launch line, a `.debug` line listing the active escape
  hatches so a debug session records exactly which were live:
  ```
  #if DEBUG
  appLog?.debug("lifecycle", "Debug flags: screen-capture opt-in \(ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? "ON" : "off"), pasteboard-privacy preview \(UserDefaults.standard.bool(forKey: "EnablePasteboardPrivacyDeveloperPreview") ? "ON" : "off")")
  #endif
  ```
  The flags enumerated: **screen-capture opt-in** (`ScreenCapturePolicy.allowsCaptureOfProtectedWindows`,
  the only `#if DEBUG` escape hatch in Core today), and the **pasteboard-privacy developer preview**
  (`EnablePasteboardPrivacyDeveloperPreview`, the Apple system default from CLAUDE.md §5). There is
  **no** test-only store or capture-bypass in the codebase today (the only `#if DEBUG` in Core is
  `ScreenCapturePolicy`), so the line lists those two and is the place a future hatch must be added.
- quit / wake-from-sleep (lower priority): `.info` `Quitting` on `applicationWillTerminate`,
  `Woke from sleep` on the `NSWorkspace.didWake` notification, category `lifecycle`. Optional; not a
  done-criterion.

### Notices

Every notice that fires and every action taken: the `onLog -> LogEntry` mapping of §3, via
`noticeCenter.onLog = { event in Task { await logStore.append(event) } }`.

## 5. The no-content invariant, made concrete

This is the release-blocker. Stated exactly:

- **A capture/paste line may carry, and only carry:** the source/target app DISPLAY NAME, the
  `PrimaryType` (an enum case name), the BYTE SIZE (an integer length), and for file copies the
  FILENAME(S) (`item.fileName` + the file-URL refs). Nothing else.
- **What is NEVER read for a log line:** the payload bytes, the decrypted text, the preview snippet,
  the image bytes, the OCR text, the pasted plaintext. The capture line is built from `item`'s
  metadata fields and `sourceAppName`, never from the `text` local or any `ContentRef.storage`
  payload. The paste line is built from the target app name and `request`'s byte counts / `concealed`
  flag, never from `request.plainText` / `request.formats[].data` contents.
- **The capture line names the SHAPE of a copy, never the payload.** `Copied 4 bytes from VS Code ·
  text` discloses the same metadata the history list already shows (source app + type + size); it
  does not duplicate the history payload, which stays encrypted in `payloads`.
- **The notice path inherits it for free:** `NoticeLogEvent` carries a `UserNotice`, which has no
  content field by construction (`UserNotice.swift:48-51`), and the §3 mapping interpolates only
  enum cases + detail metadata.
- **Nothing is logged with content anywhere**, matching the existing `privacy:`-annotated os.Logger
  discipline. The `LogStore.degrade`/append error path logs the error TYPE only, never the message.

A permission/action-needed concern cannot be silenced by anything here: recording a transition is
not suppression, and `LogStore` never touches `suppressedNotices` (the feature-15 guard is untouched).

## 6. Test plan (TDD order, security first)

XCTest. The store tests ride the existing `ClipStoreTestCase` harness (a real `ClipStore` over a temp
DB whose `dbQueue` already has the `app_log` table from the v3 migration); `LogStore(dbQueue:
store.dbQueue, policy:, now:)` reads/writes it. A `RecordingAppLog` spy (`final class RecordingAppLog:
AppLogging, @unchecked Sendable`, collecting `[LogEntry]` under a lock) backs the instrumentation
tests. Write the failing tests in this order; security first.

### Security (release blockers) — write first

| # | Test | File | Pins |
|---|---|---|---|
| 1 | `testCapturingASecretLogsShapeNeverPayload` | `CaptureCoordinatorTests` | a `ghp_…` credential capture (reuse the file's classifier fixtures) with a `RecordingAppLog`: a stored line exists carrying source app + `credential` + byte size, and NO logged message contains the token substring. RELEASE BLOCKER. |
| 2 | `testPastingASecretLogsNoPayloadAndNoSize` | (AppDelegate-level, or a VM/coordinator seam test) | a concealed `PasteRequest` -> the paste line is `Pasted a credential to …`, no byte count, no plaintext substring. |
| 3 | `testNoticeLogEntryCarriesMetadataOnly` | `NoticeLogMappingTests` | post a folder-loss + an oversize through a real `LogStore`; every persisted `message`/`kind`/`action` is metadata (folder display name, cap bytes, kind raw value); `UserNotice` has no content-bearing field (compile-time: none; runtime: the strings are the metadata). |
| 4 | `testActionTokenRoundTripsForEveryCase` | `NoticeActionLogTokenTests` | every `NoticeAction` case -> `logToken` -> `init?(logToken:)` returns the same case; an unknown token returns nil. Guards the `action` column + export stability; a new case with no token fails here. |
| 5 | `testExportIsMetadataOnly` | `LogStoreTests` | append a capture-shaped line + a notice line, `export()`, decode the JSON back: round-trips to the same entries, and (string-search) the blob contains no payload/secret. |

### The level floor (build-independent, injected policy)

| # | Test | File | Pins |
|---|---|---|---|
| 6 | `testDebugEntryPersistsUnderDebugPolicy` | `LogStoreTests` | `LogStore(policy: .debug)`; append a `.debug` entry; `recent()` returns it. |
| 7 | `testDebugEntryDroppedUnderReleasePolicy` | `LogStoreTests` | `LogStore(policy: .release)`; append the same `.debug` entry; `recent()` is empty (dropped at write, never inserted). **Both run regardless of the test build because the policy is injected, not read from `#if DEBUG`.** |
| 8 | `testInfoAndAbovePersistUnderReleasePolicy` | `LogStoreTests` | `.info`/`.warning`/`.error` all persist under `.release`. |
| 9 | `testPolicyAllowsIsFloorComparison` | `LogRetentionPolicyTests` | `.release.allows(.debug) == false`, `.allows(.info) == true`; `LogLevel` Comparable order is debug < info < warning < error. |

### Retention ring-buffer (injected clock)

| # | Test | File | Pins |
|---|---|---|---|
| 10 | `testPurgeDropsEntriesOlderThanMaxAge` | `LogStoreTests` | append entries stamped at `now - 100d` and `now - 1d` (a tiny test policy maxAge 30d); `purge(now: fixed)`; only the recent one survives. Clock injected, zero sleeps. |
| 11 | `testPurgeTrimsToMaxEntriesNewestFirst` | `LogStoreTests` | policy `maxEntries: 3`; append 5; `purge(now:)`; the 3 newest survive, oldest 2 gone. |
| 12 | `testRecentIsNewestFirst` | `LogStoreTests` | append three with increasing timestamps; `recent()` returns descending. |

### The notice trail (the onLog mapping)

| # | Test | File | Pins |
|---|---|---|---|
| 13 | `testEachTransitionMapsToADistinctEntry` | `NoticeLogMappingTests` | drive `LogStore.append(event:)` for `.posted`, `.reTriggered`, `.opened`, `.snoozed`, `.closed`, `.suppressed`, `.resolved`, `.action(.stopWatchingFolder)`; assert each persists with the expected level + message + (for action) the `action` token. |
| 14 | `testFolderLossPostedIsWarningWithFolderName` | `NoticeLogMappingTests` | `.posted` of `watchedFolderAccessLost(folderDisplayName: "Desktop")` -> `.warning`, message `Watched folder Desktop access lost`. |
| 15 | `testEndToEndNoticeTrailThroughCenter` | `NoticeCenterLogIntegrationTests` | wire `center.onLog = { Task { await store.append($0) } }`; post -> snooze -> post(re-arm) -> dismiss -> resolve; `recent()` reconstructs `[.posted, .snoozed, .reTriggered, .closed, .resolved]` in order. |

### The settings observer (every field)

| # | Test | File | Pins |
|---|---|---|---|
| 16 | `testChangeMessagesCoversEveryField` | `AppSettingsChangeMessagesTests` | start from `.default`; mutate each field one at a time; each produces exactly one metadata-only "Setting changed: …" line; no mutation is silent. The "nothing missed" guard. |
| 17 | `testNoChangeYieldsNoMessages` | `AppSettingsChangeMessagesTests` | `.default.changeMessages(since: .default) == []`. |
| 18 | `testChangeMessagesAreMetadataOnly` | `AppSettingsChangeMessagesTests` | a deny-list / watched-folder edit reports counts or display names, never anything content-bearing. |

### The shim + store hygiene

| # | Test | File | Pins |
|---|---|---|---|
| 19 | `testAppLogForwardsLevelsAndCategory` | `AppLogTests` | `AppLog(sink:)`; `info/debug/warning/error` produce `LogEntry(source: .app)` with the right level/category/message and the injected timestamp. |
| 20 | `testClearEmptiesTheStore` | `LogStoreTests` | append several; `clear()`; `recent()` empty. |
| 21 | `testRecentFiltersBySourceAndLevel` | `LogStoreTests` | mixed `.app`/`.notice` and levels; `recent(source: .notice)` and `recent(minLevel: .warning)` return the expected subsets (backs ui-19's filters). |
| 22 | `testCaptureLineNamesShapeForPlainText` | `CaptureCoordinatorTests` | a plain-text capture -> one `.info` `Copied N bytes from APP · text` line; a file capture -> the files form with the filename(s). |
| 23 | `testRoutineSkipsAreDebugTier` | `CaptureCoordinatorTests` | a duplicate / empty skip logs at `.debug` (dropped under the RELEASE floor); a deny-list / concealed skip logs at `.info`. |

Existing `CaptureCoordinatorTests` fakes need the new defaulted `appLog:` param (defaulted nil, so
they compile unchanged); the spy is added only where a test asserts a line.

### Verified by review / handed to the user (not unit)

- `AppDelegate` wiring (LogStore construction, the `onLog` swap, the AppLog injection, the lifecycle /
  security / paste / purge / migration lines, the log purge riding the cadence): review-verified,
  matching the feature-03 / feature-15 wiring precedent; the logic lives in Core and is unit-tested.
- The Settings ▸ Logs view rendering: ui-19.
- A live "lock, then read the Logs" pass: handed to the user, or `copynest-ui-automation` if opted in.

**Suite estimate:** baseline **607**; this adds roughly **23 named cases above plus the small
mapping/round-trip/store helpers**, netting about **+40**, so expect **~647**. Green is the bar; the
exact figure may shift by a case or two during implementation.

## 7. Wiring + scope

`AppDelegate.bootstrap()` after the `ClipStore` is built:

```swift
let logStore = LogStore(dbQueue: store.dbQueue, policy: .current)
self.logStore = logStore
let appLog = AppLog { entry in Task { await logStore.append(entry) } }
self.appLog = appLog
// Replace feature-15's os.Logger stub (AppDelegate.swift:162-164) with the store:
noticeCenter.onLog = { event in Task { await logStore.append(event) } }
// Migration trail:
store.appliedMigrationsThisLaunch.forEach { appLog.info("maintenance", "Database migrated (\($0))") }
// Lifecycle:
appLog.info("lifecycle", "Launched \(versionLine)" + debugSuffix)
#if DEBUG
appLog.debug("lifecycle", "Debug flags: …")
#endif
// Key unwrap (right after keyStore.loadOrCreate()):
appLog.info("security", keyStore is SecureEnclaveMasterKeyStore ? "Master key unwrapped (Secure Enclave)" : "Master key unwrapped (software)")
```

Inject `appLog` into the constructed `CaptureCoordinator` (`appLog: appLog`), `ScreenshotWatcher`
(`appLog: appLog`), and the panel VM in `openPanel()` (`appLog: appLog`). The log purge rides the
existing purge cadence: in `handleCaptureCommitted()` (the per-capture hook) and in
`purgeExpiredClips()` (panel open), add `Task { await logStore.purge(now: Date()) }` next to the
ClipStore purge, so the ring-buffer trims on the same neighbours as `purgeExpired`.

**Scope boundary:** feature-16 is the STORE + the instrumentation + the onLog wiring. The Settings ▸
Logs VIEW is ui-19, which reads `LogStore.recent`, calls `clear()`/`export()`, and renders the
per-notice lifecycle pill + interactive actions. This plan builds no UI.

## 8. Done-when (concrete, checkable)

- [ ] **The important app actions and every notice transition are recorded as metadata-only entries
      that survive relaunch.** Captures/pastes (shape lines), skips, expiries (purge counts), security
      events (lock/unlock/reveal/key-unwrap), every settings change, startup-with-version + the DEBUG
      debug-flags line, and all eight notice transitions persist to `app_log`. *Verify:* tests 1, 3,
      13-15, 16, 22-23; review of the `AppDelegate` wiring.
- [ ] **No clipboard content ever reaches the log.** A capture/paste of a secret yields a line with
      only source/type/size (and filenames for files), never the payload/preview/image bytes.
      *Verify:* tests 1, 2, 3, 5 (release blockers).
- [ ] **The level floor is build-keyed and enforced at write, provably without depending on the test
      build.** A `.debug` entry persists under the injected `.debug` policy and is dropped under the
      injected `.release` policy. *Verify:* tests 6-9.
- [ ] **Retention is a count + age ring-buffer pinned by an injected clock**, riding the existing
      purge cadence. *Verify:* tests 10-12; review of the two `purge(now:)` call sites.
- [ ] **The notice trail reconstructs the full sequence:** post, snooze, dismiss(✕), suppress,
      resolve, re-trigger, open, and each dispatched action each write a distinct entry via the onLog
      mapping. *Verify:* tests 13-15.
- [ ] **Every settings change is logged from one place**, with no field missed and metadata only.
      *Verify:* tests 16-18; the single call site in `update(settings:)`.
- [ ] **`clear()` empties the store; `export()` writes a metadata-only file.** *Verify:* tests 5, 20.
- [ ] **`onLog` is now `logStore.append`** (feature-15's stub replaced); `NoticeCenter` still does not
      import the store; Core stays UI-free. *Verify:* review of the diff; the seam is value-typed.
- [ ] **`swift build` and `swift test` green (~647).**

## Security invariants (stated explicitly)

- **METADATA ONLY, never content, never a secret, nothing logged with content.** A capture/paste line
  carries source/target app name + `PrimaryType` + byte size + filenames; the payload/preview/image/
  OCR/plaintext is never read for a log line. The notice path inherits the no-content shape from
  `UserNotice`. Release blocker; pinned by tests 1-5.
- **The level floor drops below-floor entries at write, before the INSERT**, and is enforced from the
  injected policy (never `#if DEBUG` inside the store), so it is testable independent of the build.
- **The suppress guard is untouched.** Recording a `.suppressed`/`.snoozed`/action transition is not
  suppression; `LogStore` never reads or writes `suppressedNotices`.
- **Core stays UI-free and decoupled.** `LogStore`/`LogEntry`/`AppLog` are Foundation+GRDB only;
  `NoticeCenter` keeps not importing the store (the seam is the value-typed `onLog` closure); the
  `AppLog` shim keeps the coordinator/watcher/VM from importing the store.
- **Plaintext at rest is acceptable** (no entry is sensitive), and SQLCipher (feature-10) encrypts
  `app_log` for free because it is the same DB.

---
*Generated: 2026-06-27*
*Based: docs/plan/feature-16-notice-log-store.md, docs/plan/feature-15-notice-engine-detailed.md, docs/plan/feature-03-fts5-search-detailed.md, docs/plan/ui-19-settings-logs.md, docs/design.md §7.7, CLAUDE.md §6, docs/plan/PROGRESS.md (suite 607 after feature-15 + ui-18), source at HEAD bfa5a5e: Sources/CopyNestCore/Notifications/{NoticeCenter,NoticeLifecycle,NoticeAction,UserNotice}.swift, Sources/CopyNestCore/Storage/{ClipStore,SettingsStore}.swift, Sources/CopyNestCore/Capture/{CaptureCoordinator,ScreenshotWatcher}.swift, Sources/CopyNestCore/Security/{PasteCoordinator,AuthGate,ScreenCapturePolicy}.swift, Sources/CopyNestCore/Models/{Settings,ClassifierLabel,ClipItem}.swift, Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift, Sources/CopyNestUI/About/AboutCopy.swift, Sources/CopyNestApp/AppDelegate.swift*
*Prompt: Expand the feature-16 light plan into an implementation-ready plan: the LogLevel/LogSource/LogEntry/LogRetentionPolicy/LogStore/AppLog types, the app_log additive v3 migration in ClipStore's single migrator, the onLog->LogEntry mapping for all eight NoticeTransition cases, the app-action instrumentation map (capture/paste/skip/detection/security/settings-diff/lifecycle+DEBUG-flags) with exact call sites and metadata-only message formats, the no-content invariant made concrete, the injection seams (injected policy for the floor, injected clock for retention, AppLog shim mirroring ScreenRecordingDetector/PIITagging), and the security-first TDD test order; flagging where the shipped feature-15 code and the existing storage layer differ from the light plan's assumptions.*
</content>
</invoke>
