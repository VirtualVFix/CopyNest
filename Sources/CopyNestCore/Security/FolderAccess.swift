// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import Foundation

public enum FolderAccess {
    @MainActor
    public static func presentPicker(suggested: URL? = nil, message: String? = nil) async -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.message = message ?? "Allow CopyNest to read this folder and capture screenshots saved into it."
        panel.prompt = "Grant Access"
        if let suggested {
            panel.directoryURL = suggested
        }
        let response = await panel.beginAsync()
        guard response == .OK, let url = panel.urls.first else { return nil }
        return url
    }

    public static func makeBookmark(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    public static func resolve(bookmark: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(
            resolvingBookmarkData: bookmark,
            options: [.withSecurityScope],
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
        return (url, isStale)
    }

    public static func withAccess<T>(to bookmark: Data, _ body: (URL) throws -> T) throws -> T {
        let (url, _) = try resolve(bookmark: bookmark)
        let started = url.startAccessingSecurityScopedResource()
        defer { if started { url.stopAccessingSecurityScopedResource() } }
        return try body(url)
    }

    /// Whether the folder behind `bookmark` is actually usable right now: it resolves, its
    /// security scope activates, and the directory lists. Stricter than `isReadableFile` (a POSIX
    /// `R_OK` that can return true for a path the sandbox still blocks, or false for a
    /// security-scoped dir whose scope wasn't active) -- listing is the capability the watcher
    /// needs, so grant-verification and the watcher reach the same verdict for the same bookmark.
    public static func isAccessible(bookmark: Data) -> Bool {
        ((try? withAccess(to: bookmark) { url in
            (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil
        }) ?? false)
    }
}

extension NSOpenPanel {
    @MainActor
    func beginAsync() async -> NSApplication.ModalResponse {
        await withCheckedContinuation { continuation in
            self.begin { response in
                continuation.resume(returning: response)
            }
        }
    }
}
#endif
