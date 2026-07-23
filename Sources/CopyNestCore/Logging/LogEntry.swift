// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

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
    // The notice's stable id (nil for app-source rows). Lets ui-19 thread one notice's transitions
    // in the Logs view without parsing the message string; metadata, never content.
    public let noticeID: String?
    public let message: String           // metadata only, never content
    // SQLite's implicit rowid, i.e. insertion order. FETCH-ONLY: never part of Codable persistence
    // (it's a DB artifact, not app state), nil for any entry not read back from the store.
    public let rowid: Int64?

    public init(id: UUID = UUID(), timestamp: Date, level: LogLevel, category: String,
                source: LogSource, kind: NoticeKind? = nil, action: NoticeAction? = nil,
                noticeID: String? = nil, message: String, rowid: Int64? = nil) {
        self.id = id
        self.timestamp = timestamp
        self.level = level
        self.category = category
        self.source = source
        self.kind = kind
        self.action = action
        self.noticeID = noticeID
        self.message = message
        self.rowid = rowid
    }

    // Custom Codable: action <-> logToken string (NoticeAction is not String-raw), kind <-> rawValue.
    private enum CodingKeys: String, CodingKey {
        case id, timestamp, level, category, source, kind, action, noticeID, message
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        timestamp = try c.decode(Date.self, forKey: .timestamp)
        level = try c.decode(LogLevel.self, forKey: .level)
        category = try c.decode(String.self, forKey: .category)
        source = try c.decode(LogSource.self, forKey: .source)
        kind = try c.decodeIfPresent(NoticeKind.self, forKey: .kind)
        action = try c.decodeIfPresent(String.self, forKey: .action).flatMap(NoticeAction.init(logToken:))
        noticeID = try c.decodeIfPresent(String.self, forKey: .noticeID)
        message = try c.decode(String.self, forKey: .message)
        rowid = nil
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(timestamp, forKey: .timestamp)
        try c.encode(level, forKey: .level)
        try c.encode(category, forKey: .category)
        try c.encode(source, forKey: .source)
        try c.encodeIfPresent(kind, forKey: .kind)
        try c.encodeIfPresent(action?.logToken, forKey: .action)
        try c.encodeIfPresent(noticeID, forKey: .noticeID)
        try c.encode(message, forKey: .message)
    }
}
