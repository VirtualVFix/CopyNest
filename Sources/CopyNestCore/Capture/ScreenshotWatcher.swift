// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import Darwin
import Foundation
import os

public actor ScreenshotWatcher {
    public static let imageExtensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "tif", "gif"]

    /// Folder-access diagnostics: why a folder's notice was posted or resolved. Metadata only
    /// (a folder UUID + a fixed reason string), never a path or content. Pairs with the
    /// AppDelegate "folder-access" grant log so one run shows whether a grant cleared the notice
    /// or the watcher re-posted it.
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "folder-access")

    public typealias NoticeHandler = @Sendable (UserNotice) -> Void
    /// Called with a folder id when its access-lost notice should be cleared: the folder became
    /// readable (access granted), was dropped from watching, or capture was turned off. The
    /// watcher posts the notice, so the watcher must also resolve it.
    public typealias ResolveHandler = @Sendable (UUID) -> Void

    private let coordinator: CaptureCoordinator
    private var settings: AppSettings
    private let onNotice: NoticeHandler?
    private let onResolveNotice: ResolveHandler?
    private let appLog: AppLogging?
    private var folderStates: [UUID: FolderState] = [:]
    /// Folder ids with an outstanding access-lost notice, so the watcher can clear exactly those
    /// (and only those) when a folder recovers or leaves, even folders it isn't watching now.
    private var notifiedFolders: Set<UUID> = []
    private var monotonicChangeCount: Int = 1
    private var isStarted: Bool = false
    /// fix-15: while true, `handleEvent` ignores new FSEvents entirely -- pause is a user consent
    /// boundary, so folder watch must go as silent as the poller. See `setPaused(_:)` for the
    /// resume re-baseline.
    private var isPaused: Bool = false
    /// fix-22: tracks an EXPLICIT `updateSettings` disable, not the constructor's initial
    /// `settings.screenshotAutoCaptureEnabled`. Starts permissive (true) -- the `directURL` test
    /// seam below can hand `ingest` a `settings` snapshot with capture already off (bypassing the
    /// `start()`/`isStarted` gate that would normally keep production code out of `ingest`
    /// entirely) and still expects `pumpForTesting` to ingest normally. Only a real enabled ->
    /// disabled transition through `updateSettings` should abort an in-flight ingest.
    private var captureEnabledSinceLastUpdate: Bool = true

    public init(coordinator: CaptureCoordinator, settings: AppSettings, onNotice: NoticeHandler? = nil, onResolveNotice: ResolveHandler? = nil, appLog: AppLogging? = nil) {
        self.coordinator = coordinator
        self.settings = settings
        self.onNotice = onNotice
        self.onResolveNotice = onResolveNotice
        self.appLog = appLog
    }

    /// Testability hook: bypass security-scoped bookmarks and watch a single URL directly.
    /// Production code path always uses `init(coordinator:settings:)` + `start()`.
    internal init(coordinator: CaptureCoordinator, settings: AppSettings, directURL: URL, folder: WatchedFolder, onNotice: NoticeHandler? = nil, onResolveNotice: ResolveHandler? = nil, appLog: AppLogging? = nil) {
        self.coordinator = coordinator
        self.settings = settings
        self.onNotice = onNotice
        self.onResolveNotice = onResolveNotice
        self.appLog = appLog
        let baseline = Self.listImages(at: directURL) ?? []
        let state = FolderState(folder: folder, url: directURL, securityScoped: false, lastSeen: baseline, stream: nil)
        self.folderStates = [folder.id: state]
    }

    public func updateSettings(_ settings: AppSettings) async {
        let wasEnabled = self.settings.screenshotAutoCaptureEnabled
        self.settings = settings
        captureEnabledSinceLastUpdate = settings.screenshotAutoCaptureEnabled
        if !wasEnabled, settings.screenshotAutoCaptureEnabled {
            await start()
        } else if wasEnabled, !settings.screenshotAutoCaptureEnabled {
            stop()
        } else if isStarted {
            await reconcileFolders()
        }
    }

    public func start() async {
        guard !isStarted, settings.screenshotAutoCaptureEnabled else { return }
        isStarted = true
        await reconcileFolders()
    }

    public func stop() {
        isStarted = false
        for state in folderStates.values {
            release(state)
        }
        folderStates.removeAll()
        // Capture is off: any outstanding folder-access notice is moot, so clear it. Array()
        // snapshots so resolveAccessLost can mutate notifiedFolders during the loop.
        for id in Array(notifiedFolders) {
            resolveAccessLost(id)
        }
    }

    /// fix-15: pause/resume folder-watch ingestion alongside the poller. `handleEvent` no-ops
    /// entirely while paused, so nothing observed during the pause updates `lastSeen`. On resume
    /// every watched folder's `lastSeen` is re-baselined to what's on disk right now, so a file
    /// that appeared while paused reads as "already seen" instead of "new" on the next event --
    /// mirrors the poller re-syncing `lastChangeCount` on resume: off the record, not replayed.
    public func setPaused(_ paused: Bool) {
        isPaused = paused
        guard !paused else { return }
        folderStates = folderStates.mapValues { state in
            var state = state
            if let listing = Self.listImages(at: state.url) {
                state.lastSeen = listing
                state.needsRebaseline = false
            } else {
                // Folder unlistable at this instant (permission hiccup, transient FS blip): keep
                // the pre-pause lastSeen and defer the rebaseline to handleEvent's first successful
                // listing. Zeroing here would make that listing look like everything is "newly
                // seen" once the folder recovers, replaying pause-era files -- failure direction
                // must always be "drop", never "replay".
                state.needsRebaseline = true
            }
            return state
        }
    }

    private func reconcileFolders() async {
        let desired = Set(settings.watchedFolders.map(\.id))

        for id in folderStates.keys where !desired.contains(id) {
            if let state = folderStates.removeValue(forKey: id) {
                release(state)
            }
        }

        // Clear notices for folders no longer in settings. The drop loop above only covers
        // folders we were actively watching; a folder that LOST access (never entered
        // folderStates) and is then removed via Settings would otherwise keep its stale notice.
        // filter() snapshots so resolveAccessLost can mutate notifiedFolders during the loop.
        for id in notifiedFolders.filter({ !desired.contains($0) }) {
            resolveAccessLost(id)
        }

        for folder in settings.watchedFolders {
            if folderStates[folder.id] != nil { continue }
            await startWatching(folder)
        }
    }

    private func release(_ state: FolderState) {
        state.stream?.invalidate()
        if state.securityScoped {
            state.url.stopAccessingSecurityScopedResource()
        }
    }

    private func startWatching(_ folder: WatchedFolder) async {
        let url: URL
        let securityScoped: Bool
        if let bookmark = folder.bookmarkData {
            guard let (resolved, _) = try? FolderAccess.resolve(bookmark: bookmark) else {
                // Bookmark stale or denied. Leave the entry out and surface a permission notice
                // so the user can re-grant; without this the screenshot relay silently stops.
                postAccessLost(folder, reason: "bookmark-resolve-failed")
                return
            }
            url = resolved
            securityScoped = url.startAccessingSecurityScopedResource()
        } else if folder.isDefault {
            // Seeded default (Desktop) with no granted bookmark yet. Resolve the real path
            // directly: works in the unsandboxed build; under the sandbox the readability check
            // below fails and we surface the access-lost notice so the user grants once.
            url = Self.realHomeDesktopURL()
            securityScoped = false
        } else {
            postAccessLost(folder, reason: "no-bookmark")
            return
        }

        // Capability test, not a POSIX R_OK: actually list the directory. isReadableFile can
        // return false for a security-scoped dir even when the scope is active, which would
        // (wrongly) re-post an access-lost notice the user just cleared. Listing is also exactly
        // what the relay needs, and matches FolderAccess.isAccessible so grant-verify and the
        // watcher never disagree about the same bookmark.
        guard (try? FileManager.default.contentsOfDirectory(atPath: url.path)) != nil else {
            if securityScoped { url.stopAccessingSecurityScopedResource() }
            postAccessLost(folder, reason: "not-listable scoped=\(securityScoped)")
            return
        }

        let baseline = Self.listImages(at: url) ?? []
        let stream = DirectoryStream(url: url) { [weak self] changed in
            Task { await self?.handleEvent(folderID: folder.id, urls: changed) }
        }
        let state = FolderState(folder: folder, url: url, securityScoped: securityScoped, lastSeen: baseline, stream: stream)
        folderStates[folder.id] = state
        stream.start()
        // Access is confirmed readable: clear any access-lost notice we'd posted for this folder.
        resolveAccessLost(folder.id)
    }

    /// Post the access-lost notice and remember the folder, so the watcher can later clear
    /// exactly this notice once the folder recovers or leaves.
    private func postAccessLost(_ folder: WatchedFolder, reason: String) {
        Self.log.error("watcher: post access-lost folder=\(folder.id, privacy: .public) reason=\(reason, privacy: .public)")
        notifiedFolders.insert(folder.id)
        onNotice?(.watchedFolderAccessLost(folderID: folder.id, folderDisplayName: folder.displayName))
    }

    /// Clear the outstanding access-lost notice for a folder, if one was posted. No-op otherwise,
    /// so a folder that never failed doesn't fire a spurious resolve.
    private func resolveAccessLost(_ folderID: UUID) {
        guard notifiedFolders.remove(folderID) != nil else { return }
        Self.log.info("watcher: resolve access-lost folder=\(folderID, privacy: .public)")
        onResolveNotice?(folderID)
    }

    /// The real (non-container) ~/Desktop, resolved via the password database so it works even
    /// under the App Sandbox where `NSHomeDirectory()` returns the container. Access still
    /// requires a grant in the sandboxed build; this only resolves the path to watch.
    public static func realHomeDesktopURL() -> URL {
        let home: String
        if let pw = getpwuid(getuid()) {
            home = String(cString: pw.pointee.pw_dir)
        } else {
            home = NSHomeDirectory()
        }
        return URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("Desktop", isDirectory: true)
    }

    internal func handleEvent(folderID: UUID, urls: [URL]) async {
        // fix-15: paused -- ignore the event entirely, and leave lastSeen untouched so a resume
        // re-baseline (setPaused(false)) is the only thing that can mark a pause-era file "seen".
        guard !isPaused else { return }
        guard var state = folderStates[folderID] else { return }
        guard let current = Self.listImages(at: state.url) else {
            // Listing failed (transient FS/permission hiccup, or still unlistable after a resume).
            // Never zero lastSeen on error -- that would make the NEXT successful listing look like
            // everything is "newly seen" and replay pause-era files. Leave state untouched and wait.
            return
        }
        let newly: Set<String>
        if state.needsRebaseline {
            // First successful listing since a resume landed on an unlistable folder: adopt it as
            // the baseline wholesale so pause-era files are dropped, not replayed as "newly seen".
            newly = []
            state.needsRebaseline = false
        } else {
            newly = current.subtracting(state.lastSeen)
        }
        state.lastSeen = current
        folderStates[folderID] = state

        _ = urls // FSEvent payload is advisory; truth is rederived from listImages above.
        let folderSnapshot = state.folder
        await withTaskGroup(of: Void.self) { group in
            for fileURL in newly.map({ URL(fileURLWithPath: $0) }) {
                guard Self.imageExtensions.contains(fileURL.pathExtension.lowercased()) else { continue }
                group.addTask { [weak self] in
                    guard let self else { return }
                    guard await Self.awaitStableSize(at: fileURL) else { return }
                    await self.ingest(fileURL: fileURL, folder: folderSnapshot)
                }
            }
        }
    }

    /// Test seam. Drains a single event cycle on demand.
    internal func pumpForTesting(folderID: UUID) async {
        await handleEvent(folderID: folderID, urls: [])
    }

    /// fix-22: pure read-decision from a file's ATTRIBUTE size (no I/O), so `ingest` can reject
    /// an oversized file before ever calling `Data(contentsOf:)`. The oversize check downstream is
    /// a strict `>`, so a file exactly at the cap is in bounds and may be read.
    static func shouldReadBytes(forAttributeSize size: Int, maxImageBytes: Int) -> Bool {
        size <= maxImageBytes
    }

    /// The file's size attribute, read without touching its bytes. Shared by `awaitStableSize`
    /// (compares two reads 250ms apart) and `ingest`'s pre-read size gate, so there's one place
    /// that knows how to ask the filesystem for a size instead of two `attributesOfItem` calls.
    private static func attributeSize(atPath path: String) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? Int
    }

    static func awaitStableSize(at url: URL) async -> Bool {
        guard let first = attributeSize(atPath: url.path) else { return false }
        try? await Task.sleep(nanoseconds: 250_000_000)
        guard let second = attributeSize(atPath: url.path) else { return false }
        return first > 0 && first == second
    }

    private func ingest(fileURL: URL, folder: WatchedFolder) async {
        // fix-15/fix-22: re-check after the awaitStableSize wait (the actor was free during it, so
        // a pause OR a mid-flight capture-disable can have landed here -- the same race, the same
        // single recheck point). Abort before any store write, never after.
        guard !isPaused, captureEnabledSinceLastUpdate else { return }

        // fix-22: decide from the file's ATTRIBUTE size before touching the bytes, so an oversized
        // screenshot (multi-GB) is never loaded into memory just to be rejected. The post-read
        // check below stays as a backstop for when the attribute is unreadable.
        if let size = Self.attributeSize(atPath: fileURL.path),
           !Self.shouldReadBytes(forAttributeSize: size, maxImageBytes: settings.maxImageBytes) {
            onNotice?(.oversizedImage(limitBytes: settings.maxImageBytes, sourceApp: folder.displayName))
            return
        }

        guard let data = try? Data(contentsOf: fileURL) else { return }
        if data.count > settings.maxImageBytes {
            // Same oversize advisory as the clipboard path (req-3): a watched screenshot too big
            // for the cap is skipped, not silently dropped. Metadata only (the cap + folder name).
            onNotice?(.oversizedImage(limitBytes: settings.maxImageBytes, sourceApp: folder.displayName))
            return
        }

        // Metadata-only detection line (feature-16): the filename + folder display name, never the
        // image bytes. The coordinator's "Captured image …" line follows once it stores the row.
        appLog?.info("folder-access", "Detected new screenshot \(fileURL.lastPathComponent) in \(folder.displayName)")

        let uti = Self.uti(forExtension: fileURL.pathExtension.lowercased())
        let snapshot = InMemoryPasteboardSnapshot(
            changeCount: nextChangeCount(),
            payload: [uti: data]
        )

        let (sourceBundleID, sourceAppName) = await attribution(for: fileURL, folder: folder)
        await coordinator.handle(
            snapshot: snapshot,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            suggestedName: fileURL.lastPathComponent,
            // Folder-watch is gated by screenshotAutoCaptureEnabled (this watcher only runs when
            // it's on); don't also gate it on the clipboard-image toggle, which is independent.
            gateClipboardImages: false
        )
    }

    private func attribution(for fileURL: URL, folder: WatchedFolder) async -> (String?, String?) {
        if let bundle = Self.extendedAttribute(name: "com.apple.metadata:kMDItemCFBundleIdentifier", at: fileURL) {
            let resolved = await Self.appName(forBundleID: bundle)
            return (bundle, resolved ?? folder.displayName)
        }
        return ("file.watcher", folder.displayName)
    }

    /// Launch Services lookup. Returns the localized app name (e.g. `Slack`) for a known
    /// bundle ID, or nil if the system has no app registered for it.
    @MainActor
    private static func appName(forBundleID bundleID: String) -> String? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else {
            return nil
        }
        let display = FileManager.default.displayName(atPath: url.path)
        return display.isEmpty ? nil : display
    }

    private func nextChangeCount() -> Int {
        monotonicChangeCount += 1
        return monotonicChangeCount
    }

    /// nil means the listing threw (unlistable folder); an empty set means it succeeded and found
    /// nothing. Callers that don't need to tell those apart (initial baselines, where there's no
    /// prior lastSeen to protect) can `?? []`; the resume/handleEvent paths must not.
    static func listImages(at url: URL) -> Set<String>? {
        let fm = FileManager.default
        guard let entries = try? fm.contentsOfDirectory(atPath: url.path) else { return nil }
        return Set(entries.compactMap { name -> String? in
            let lower = (name as NSString).pathExtension.lowercased()
            guard imageExtensions.contains(lower) else { return nil }
            return url.appendingPathComponent(name).path
        })
    }

    public static func uti(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "png":         return "public.png"
        case "jpg", "jpeg": return "public.jpeg"
        case "heic":        return "public.heic"
        case "tiff", "tif": return "public.tiff"
        case "gif":         return "com.compuserve.gif"
        default:            return "public.image"
        }
    }

    private static func extendedAttribute(name: String, at url: URL) -> String? {
        let bufSize = getxattr(url.path, name, nil, 0, 0, 0)
        guard bufSize > 0 else { return nil }
        var buf = [UInt8](repeating: 0, count: bufSize)
        let read = getxattr(url.path, name, &buf, bufSize, 0, 0)
        guard read > 0 else { return nil }
        let data = Data(buf.prefix(read))
        // Spotlight `com.apple.metadata:*` xattrs are bplist-wrapped. If the data sniffs
        // as a bplist, only the parsed value counts; a fall-through UTF-8 decode of the
        // bplist bytes would yield "bplist00…" garbage and become a bogus bundle ID.
        if data.starts(with: [0x62, 0x70, 0x6C, 0x69, 0x73, 0x74]) { // "bplist"
            guard let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) else {
                return nil
            }
            if let s = plist as? String { return s }
            if let arr = plist as? [String], let first = arr.first { return first }
            return nil
        }
        return String(data: data, encoding: .utf8)?.trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
    }
}

private struct FolderState {
    let folder: WatchedFolder
    let url: URL
    let securityScoped: Bool
    var lastSeen: Set<String>
    var stream: DirectoryStream?
    /// Set when a resume's re-baseline listing threw (folder unlistable at that instant). The next
    /// SUCCESSFUL listing in handleEvent adopts itself as the baseline instead of diffing against
    /// the stale pre-pause lastSeen, so pause-era files are dropped rather than replayed once the
    /// folder recovers.
    var needsRebaseline: Bool = false
}

private final class DirectoryStream {
    private let url: URL
    private let onChange: @Sendable ([URL]) -> Void
    private var source: DispatchSourceFileSystemObject?
    private var descriptor: Int32 = -1

    init(url: URL, onChange: @escaping @Sendable ([URL]) -> Void) {
        self.url = url
        self.onChange = onChange
    }

    func start() {
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return }
        descriptor = fd
        let queue = DispatchQueue(label: "ai.copynest.screenshot-watcher.\(url.lastPathComponent)")
        let src = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: [.write, .extend, .delete, .rename], queue: queue)
        let captured = url
        src.setEventHandler { [onChange] in
            onChange([captured])
        }
        src.setCancelHandler { [fd] in
            close(fd)
        }
        source = src
        src.resume()
    }

    func invalidate() {
        source?.cancel()
        source = nil
    }
}
#endif
