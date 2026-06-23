// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import SwiftUI
import AppKit
import CopyNestCore

public struct WatchedFoldersList: View {
    @Binding var folders: [WatchedFolder]
    @State private var isPickingFolder: Bool = false

    public init(folders: Binding<[WatchedFolder]>) {
        self._folders = folders
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(folders) { folder in
                HStack(spacing: 8) {
                    Image(systemName: "folder")
                        .foregroundStyle(.secondary)
                    Text(folder.displayName)
                        .font(.system(size: 13))
                    // A seeded default (Desktop) with no granted bookmark yet: in the sandboxed
                    // build the user grants it once here; unsandboxed it already works.
                    if folder.bookmarkData == nil {
                        Button("Grant Access…") {
                            Task { await grantAccess(to: folder) }
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .disabled(isPickingFolder)
                    }
                    Spacer()
                    Button {
                        folders.removeAll { $0.id == folder.id }
                    } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                }
                .padding(.vertical, 4)
                Divider()
            }

            Button {
                Task { await addFolder() }
            } label: {
                Label("Add folder…", systemImage: "plus")
            }
            .buttonStyle(.borderless)
            .disabled(isPickingFolder)
        }
    }

    @MainActor
    private func addFolder() async {
        isPickingFolder = true
        defer { isPickingFolder = false }
        guard let url = await FolderAccess.presentPicker(
            suggested: nil,
            message: "Choose a folder to watch for new screenshots."
        ) else { return }
        guard let bookmark = try? FolderAccess.makeBookmark(for: url) else { return }
        // Already watching this path? If it matches an ungranted seed (the Desktop default, no
        // bookmark yet), grant that entry in place instead of appending a duplicate row.
        if let idx = folders.firstIndex(where: { Self.watches($0, url: url) }) {
            if folders[idx].bookmarkData == nil {
                folders[idx].bookmarkData = bookmark
                folders[idx].displayName = url.lastPathComponent
            }
            return
        }
        folders.append(WatchedFolder(
            displayName: url.lastPathComponent,
            bookmarkData: bookmark
        ))
    }

    /// Whether `folder` already watches `url`: a granted entry compares its resolved bookmark
    /// path; an ungranted default (the seeded Desktop, no bookmark) compares its target path.
    /// Standardized so a trailing slash or symlink doesn't read as a different folder.
    private static func watches(_ folder: WatchedFolder, url: URL) -> Bool {
        let target = url.standardizedFileURL
        if let bookmark = folder.bookmarkData {
            return (try? FolderAccess.resolve(bookmark: bookmark).url)?.standardizedFileURL == target
        }
        if folder.isDefault {
            return ScreenshotWatcher.realHomeDesktopURL().standardizedFileURL == target
        }
        return false
    }

    /// Grant a folder that has no bookmark yet (the seeded Desktop default). Picker is
    /// pre-pointed at the real Desktop for the default entry; on success we store the
    /// security-scoped bookmark against the SAME id so the watcher picks it up on the next
    /// settings update.
    @MainActor
    private func grantAccess(to folder: WatchedFolder) async {
        isPickingFolder = true
        defer { isPickingFolder = false }
        let suggested = folder.isDefault ? ScreenshotWatcher.realHomeDesktopURL() : nil
        guard
            let url = await FolderAccess.presentPicker(
                suggested: suggested,
                message: "Grant access to \(folder.displayName) so CopyNest can watch it for screenshots."
            ),
            let bookmark = try? FolderAccess.makeBookmark(for: url),
            let idx = folders.firstIndex(where: { $0.id == folder.id })
        else { return }
        folders[idx].bookmarkData = bookmark
        folders[idx].displayName = url.lastPathComponent
    }
}
#endif
