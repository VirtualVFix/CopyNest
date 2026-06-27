// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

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
