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
        if folders.contains(where: { (try? FolderAccess.resolve(bookmark: $0.bookmarkData).url) == url }) { return }
        folders.append(WatchedFolder(
            displayName: url.lastPathComponent,
            bookmarkData: bookmark
        ))
    }
}
#endif
