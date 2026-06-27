// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The read seam ui-19's `LogsViewModel` injects, so the view model is unit-testable without GRDB
/// or a live app. `LogStore` already has these exact signatures, so the conformance is empty and
/// adds no behaviour. Sendable: the view model holds it across the load `Task`. Everything it
/// returns is metadata only (`LogEntry` has no content field), so this seam can never surface
/// clipboard content.
public protocol LogReading: Sendable {
    func recent(limit: Int, source: LogSource?, minLevel: LogLevel?) async -> [LogEntry]
    func clear() async
    func export() async -> Data
}

extension LogStore: LogReading {}
