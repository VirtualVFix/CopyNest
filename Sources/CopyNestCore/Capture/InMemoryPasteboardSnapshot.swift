// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import Foundation

/// In-memory `PasteboardSnapshotting` implementation used by `ScreenshotWatcher`
/// to feed file bytes through the existing capture pipeline without parallel ingestion code.
public struct InMemoryPasteboardSnapshot: PasteboardSnapshotting, Sendable {
    public let changeCount: Int
    private let payload: [String: Data]
    public let pasteboardAccess: PasteboardAccess

    public init(changeCount: Int,
                payload: [String: Data],
                pasteboardAccess: PasteboardAccess = .unknown) {
        self.changeCount = changeCount
        self.payload = payload
        self.pasteboardAccess = pasteboardAccess
    }

    public func types() -> [String] {
        Array(payload.keys)
    }

    public func data(forType type: String) -> Data? {
        payload[type]
    }

    public func string(forType type: String) -> String? {
        guard let data = payload[type] else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
#endif
