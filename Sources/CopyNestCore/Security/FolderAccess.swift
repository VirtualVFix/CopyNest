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
        panel.message = message ?? "Grant CopyNest read access to this folder so it can capture screenshots saved into it."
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

/// Best-effort lookup of the macOS screencapture target folder.
/// Reads `com.apple.screencapture.location` from the user's defaults; falls back to `~/Desktop`.
public enum ScreenCaptureLocation {
    public static func resolve() -> URL {
        let defaults = UserDefaults(suiteName: "com.apple.screencapture")
        if let path = defaults?.string(forKey: "location"), !path.isEmpty {
            let expanded = (path as NSString).expandingTildeInPath
            return URL(fileURLWithPath: expanded, isDirectory: true)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Desktop", isDirectory: true)
    }
}
#endif
