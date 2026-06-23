// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct WatchedFolder: Codable, Hashable, Sendable, Identifiable {
    public let id: UUID
    public var displayName: String
    /// nil for a seeded default entry (e.g. Desktop) that hasn't been granted a
    /// security-scoped bookmark yet. ScreenshotWatcher resolves a default entry's real path
    /// directly (works unsandboxed); the signed sandbox build prompts for a one-time grant.
    public var bookmarkData: Data?
    /// True for the built-in Desktop entry seeded by `AppSettings.default`. Distinguishes a
    /// not-yet-granted default from a user-picked folder so the watcher and settings UI can
    /// resolve/grant it specially.
    public var isDefault: Bool

    public init(id: UUID = UUID(), displayName: String, bookmarkData: Data?, isDefault: Bool = false) {
        self.id = id
        self.displayName = displayName
        self.bookmarkData = bookmarkData
        self.isDefault = isDefault
    }

    // Custom decode so older persisted blobs (non-optional bookmarkData, no isDefault) still
    // load: a missing `isDefault` defaults to false, and a present `bookmarkData` decodes as
    // the optional it now is.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try c.decode(UUID.self, forKey: .id)
        self.displayName = try c.decode(String.self, forKey: .displayName)
        self.bookmarkData = try c.decodeIfPresent(Data.self, forKey: .bookmarkData)
        self.isDefault = try c.decodeIfPresent(Bool.self, forKey: .isDefault) ?? false
    }
}

public extension WatchedFolder {
    /// The built-in Desktop entry seeded into a fresh `AppSettings.default` (macOS saves
    /// screenshots there). Fixed id so it's stable across setting reloads and recognizable by
    /// the watcher/settings UI. No bookmark yet: the unsandboxed build resolves the real Desktop
    /// directly; the signed sandbox build prompts for a one-time grant.
    static var defaultDesktop: WatchedFolder {
        WatchedFolder(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000DE5C0")!,
            displayName: "Desktop",
            bookmarkData: nil,
            isDefault: true
        )
    }
}
