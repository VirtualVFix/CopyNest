// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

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
        self.now = now
        self.sink = sink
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
