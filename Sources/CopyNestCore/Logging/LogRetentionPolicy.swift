// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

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
        self.maxEntries = maxEntries
        self.maxAge = maxAge
        self.minLevel = minLevel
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
