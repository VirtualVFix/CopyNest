// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import GRDB
import os

/// The metadata-only activity-log store backing ui-19. Writes the important app actions
/// (`source: .app`, via the AppLog shim) and every notice transition (`source: .notice`, via
/// `noticeCenter.onLog`) to the `app_log` table in the shared ClipStore DB. NO clipboard content
/// ever reaches it, by construction: every message is built from shape metadata, and the notice
/// path carries a `UserNotice` that has no content field. Plaintext at rest is correct here (no
/// entry is sensitive); SQLCipher (feature-10) encrypts it for free since it is the same DB.
///
/// A `final class Sendable`, matching `ClipStore`: GRDB's `DatabaseQueue` serializes its own access
/// and is `Sendable`, so `onLog`'s synchronous closure can wrap `append` in a `Task` exactly as the
/// feature-15 stub did.
public final class LogStore: Sendable {
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "log")
    private let dbQueue: DatabaseQueue
    private let policy: LogRetentionPolicy
    private let now: @Sendable () -> Date

    /// Newest-first: timestamp desc, then rowid (insertion order) desc as the deterministic
    /// same-timestamp tiebreak (fix-07). The random `id` UUID has no insertion ordering, but
    /// SQLite's implicit rowid does. Shared between `recent()`'s SELECT and `purge()`'s keep-set so
    /// the two queries can't drift apart.
    private static let newestFirstOrder = "timestamp DESC, rowid DESC"

    /// Shares the ClipStore queue (same prepareDatabase, and the SQLCipher key once feature-10
    /// lands). The `app_log` table is created by ClipStore's v3 migration, so the queue already has it.
    public init(dbQueue: DatabaseQueue, policy: LogRetentionPolicy, now: @escaping @Sendable () -> Date = Date.init) {
        self.dbQueue = dbQueue
        self.policy = policy
        self.now = now
    }

    /// Append one entry. The LEVEL FLOOR drop happens HERE, before the INSERT: an entry below
    /// `policy.minLevel` is never persisted (a `.debug` entry under RELEASE simply returns). The
    /// floor is read from the injected policy, never `#if DEBUG`, so it is testable both ways.
    /// Non-throwing: a log write must never fail a capture/paste; any GRDB error degrades to a
    /// type-only os.Logger line (never the message), mirroring the capture path's discipline.
    public func append(_ entry: LogEntry) async {
        guard policy.allows(entry.level) else { return }
        do {
            try await dbQueue.write { db in
                try db.execute(sql: """
                    INSERT INTO app_log (id, timestamp, level, category, source, kind, action, notice_id, message)
                    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
                    """, arguments: [
                        entry.id.uuidString, entry.timestamp.timeIntervalSince1970,
                        entry.level.rawValue, entry.category, entry.source.rawValue,
                        entry.kind?.rawValue, entry.action?.logToken, entry.noticeID, entry.message
                    ])
            }
        } catch {
            Self.log.error("log append failed: \(String(describing: type(of: error)), privacy: .public)")
        }
    }

    /// Map a notice transition to a `LogEntry(source: .notice)` and append it. The event's
    /// `UserNotice` is metadata only BY CONSTRUCTION (no content field), so this can never carry
    /// content. Stamps with the injected clock here; the app's onLog wiring instead stamps the
    /// entry synchronously (see `makeEntry`) so near-simultaneous transitions keep their post order
    /// even though each append rides its own Task.
    public func append(_ event: NoticeLogEvent) async {
        await append(Self.makeEntry(for: event, now: now()))
    }

    /// Build the metadata-only `LogEntry` for a notice transition WITHOUT touching the store, so the
    /// caller can stamp `now` synchronously at emit time and preserve order across async appends.
    public static func makeEntry(for event: NoticeLogEvent, now: Date) -> LogEntry {
        LogEntry(
            timestamp: now,
            level: logLevel(for: event),
            category: "notice",
            source: .notice,
            kind: event.notice.kind,
            action: action(in: event.transition),
            noticeID: event.notice.id,
            message: logMessage(for: event)
        )
    }

    /// Newest first. ui-19 reads this; the level/source filters are optional so the same query backs
    /// the unfiltered feed and the filtered views. The level filter can never drop below the build
    /// floor because nothing below the floor was ever written.
    public func recent(limit: Int = 500, source: LogSource? = nil, minLevel: LogLevel? = nil) async -> [LogEntry] {
        (try? await dbQueue.read { db in
            var conditions: [String] = []
            var arguments: [DatabaseValueConvertible] = []
            if let source {
                conditions.append("source = ?")
                arguments.append(source.rawValue)
            }
            if let minLevel {
                let allowed = LogLevel.allCases.filter { $0 >= minLevel }.map(\.rawValue)
                conditions.append("level IN (\(allowed.map { _ in "?" }.joined(separator: ",")))")
                arguments.append(contentsOf: allowed)
            }
            let whereClause = conditions.isEmpty ? "" : "WHERE \(conditions.joined(separator: " AND "))"
            arguments.append(limit)
            let rows = try Row.fetchAll(db, sql: """
                SELECT rowid, id, timestamp, level, category, source, kind, action, notice_id, message
                FROM app_log \(whereClause)
                ORDER BY \(Self.newestFirstOrder)
                LIMIT ?
                """, arguments: StatementArguments(arguments))
            return rows.compactMap(Self.entry(from:))
        }) ?? []
    }

    /// The ring-buffer, run on the existing purge cadence (capture commit + panel open). Deletes
    /// entries older than `maxAge`, then trims to the `maxEntries` newest. `now` is passed in so the
    /// age test is deterministic (the injected-clock pattern). Non-throwing.
    public func purge(now: Date) async {
        do {
            try await dbQueue.write { db in
                try db.execute(sql: "DELETE FROM app_log WHERE timestamp < ?",
                               arguments: [now.timeIntervalSince1970 - policy.maxAge])
                try db.execute(sql: """
                    DELETE FROM app_log WHERE id NOT IN
                        (SELECT id FROM app_log ORDER BY \(Self.newestFirstOrder) LIMIT ?)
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
    /// CONSTRUCTION (`LogEntry` has no content field), so there is nothing to mask.
    public func export() async -> Data {
        let entries = await recent(limit: policy.maxEntries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        return (try? encoder.encode(entries)) ?? Data("[]".utf8)
    }

    // MARK: Row mapping

    private static func entry(from row: Row) -> LogEntry? {
        guard let idString: String = row["id"], let id = UUID(uuidString: idString),
              let timestamp: Double = row["timestamp"],
              let levelRaw: String = row["level"], let level = LogLevel(rawValue: levelRaw),
              let category: String = row["category"],
              let sourceRaw: String = row["source"], let source = LogSource(rawValue: sourceRaw),
              let message: String = row["message"]
        else { return nil }
        let kind = (row["kind"] as String?).flatMap(NoticeKind.init(rawValue:))
        let action = (row["action"] as String?).flatMap(NoticeAction.init(logToken:))
        let noticeID = row["notice_id"] as String?
        let rowid = row["rowid"] as Int64?
        return LogEntry(id: id, timestamp: Date(timeIntervalSince1970: timestamp), level: level,
                        category: category, source: source, kind: kind, action: action,
                        noticeID: noticeID, message: message, rowid: rowid)
    }

    // MARK: Notice transition mapping (unit-tested through append(event:) + recent())

    static func action(in transition: NoticeTransition) -> NoticeAction? {
        if case .action(let a) = transition { return a }
        return nil
    }

    /// The fired condition's own weight drives a `.posted`/`.reTriggered` level (a failed capture or
    /// lost folder is action-needed); the `.opened` click trail is `.debug` (a developer nicety,
    /// dropped under the RELEASE floor); every other transition is `.info`.
    static func logLevel(for event: NoticeLogEvent) -> LogLevel {
        switch event.transition {
        case .opened:
            return .debug
        case .posted, .reTriggered:
            switch event.notice.kind {
            case .clipboardCaptureFailed: return .error
            case .watchedFolderAccessLost: return .warning
            case .clipboardAccessNeeded, .screenRecordingNeeded: return .warning
            case .oversizedImageSkipped: return .info
            case .settingsReset: return .warning
            case .oversizedTextSkipped: return .info
            case .decryptFailure: return .warning
            case .secureEnclaveFallback: return .warning
            }
        default:
            return .info
        }
    }

    static func logMessage(for event: NoticeLogEvent) -> String {
        let notice = event.notice
        switch event.transition {
        case .posted:
            return postedMessage(notice)
        case .reTriggered:
            return "Re-triggered: " + postedMessage(notice)
        case .opened:
            return "Opened notice: \(notice.kind.rawValue)"
        case .snoozed:
            return "Snoozed notice: \(notice.kind.rawValue)"
        case .closed:
            return "Closed notice: \(notice.kind.rawValue)"
        case .suppressed:
            return "Muted notice (don't show again): \(notice.kind.rawValue)"
        case .resolved:
            return "Resolved notice: \(notice.kind.rawValue)"
        case .action(let action):
            return actionMessage(action, notice)
        }
    }

    private static func postedMessage(_ notice: UserNotice) -> String {
        switch notice.detail {
        case .watchedFolderAccessLost(_, let name):
            return "Watched folder \(name) access lost"
        case .oversizedImage(let limitBytes, let sourceApp):
            let from = sourceApp.map { " from \($0)" } ?? ""
            return "Image skipped: over \(LogMessage.formatBytes(limitBytes)) cap\(from)"
        case .captureFailed(let reason, _):
            return "Capture failed: \(reason.rawValue)"
        case .permissionNeeded(let capability):
            switch capability {
            case .clipboard:       return "Clipboard access needed"
            case .screenRecording: return "Screen recording access needed"
            }
        case .settingsReset:
            return "Settings reset: some fields reverted to defaults"
        case .oversizedText(let limitBytes, let sourceApp):
            let from = sourceApp.map { " from \($0)" } ?? ""
            return "Copy skipped: over \(LogMessage.formatBytes(limitBytes)) cap\(from)"
        case .decryptFailure:
            return "\(notice.count) item(s) could not be decrypted"
        case .secureEnclaveFallback:
            return "Master key encryption downgraded to software"
        }
    }

    private static func actionMessage(_ action: NoticeAction, _ notice: UserNotice) -> String {
        switch action {
        case .stopWatchingFolder:
            if case .watchedFolderAccessLost(_, let name) = notice.detail { return "Stopped watching \(name)" }
            return "Stopped watching folder"
        case .grantFolderAccess:
            if case .watchedFolderAccessLost(_, let name) = notice.detail { return "Granted access to \(name)" }
            return "Granted folder access"
        case .disableFolderWatching:
            return "Turned off folder watching"
        case .disableCapture:
            return "Disabled clipboard image capture"
        case .raiseLimit:
            return "Opened settings to raise the image cap"
        case .suppressAdvisory:
            return "Muted notice (don't show again): \(notice.kind.rawValue)"
        case .later:
            return "Snoozed notice: \(notice.kind.rawValue)"
        case .dismiss:
            return "Closed notice: \(notice.kind.rawValue)"
        case .reviewPermissions:
            return "Opened the Permissions settings"
        case .grantClipboardAccess:
            return "Requested clipboard access"
        case .openScreenRecordingSettings:
            return "Opened Screen Recording settings"
        }
    }
}
