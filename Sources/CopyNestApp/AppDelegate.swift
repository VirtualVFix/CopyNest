// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit) && canImport(SwiftUI)
import AppKit
import SwiftUI
import Combine
import CryptoKit
import GRDB
import CopyNestCore
import CopyNestUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var settings: AppSettings = .default

    private var menuBar: MenuBarController?
    private var poller: PasteboardPoller?
    private var workspace: WorkspaceObserver?
    private var coordinator: CaptureCoordinator?
    private var store: ClipStore?
    private var dbQueue: DatabaseQueue?
    private var crypto: CryptoBox?
    private var panel: PanelWindow?
    private var panelVM: HistoryPanelViewModel?
    private var pasteCoordinator: PasteCoordinator?
    private var recordingDetector: ScreenRecordingDetector?
    private var screenshotWatcher: ScreenshotWatcher?
    private var paused: Bool = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // LSUIElement equivalent.

        do {
            try bootstrap()
        } catch {
            NSApp.presentError(error)
        }
    }

    func update(settings: AppSettings) {
        self.settings = settings
        Task { await poller?.updateSettings(settings) }
        Task { await coordinator?.updateSettings(settings) }
        Task { await screenshotWatcher?.updateSettings(settings) }
    }

    private func bootstrap() throws {
        let keyStore = KeychainMasterKeyStore()
        let (key, keyID) = try keyStore.loadOrCreate()
        let crypto = CryptoBox(key: key, keyID: keyID)
        self.crypto = crypto

        let dbDir = try Self.databaseDirectory()
        let dbPath = dbDir.appendingPathComponent("clipboard.sqlite").path

        let store = try ClipStore(databasePath: dbPath, crypto: crypto)
        self.store = store
        // Share the store's configured queue so HistoryQuery sees the same prepareDatabase
        // (and, once enabled, the SQLCipher key) as writers.
        self.dbQueue = store.dbQueue

        let classifier = Classifier()
        let coordinator = CaptureCoordinator(
            settings: settings,
            store: store,
            classifier: classifier,
            crypto: crypto
        )
        self.coordinator = coordinator

        let workspace = WorkspaceObserver { [weak self] _, _ in
            Task { await self?.poller?.boost() }
        }
        workspace.start()
        self.workspace = workspace

        let poller = PasteboardPoller(settings: settings)
        self.poller = poller
        startPolling(poller, coordinator: coordinator)

        self.pasteCoordinator = PasteCoordinator()

        let recordingDetector = ScreenRecordingDetector()
        recordingDetector.start()
        self.recordingDetector = recordingDetector

        let screenshotWatcher = ScreenshotWatcher(coordinator: coordinator, settings: settings)
        self.screenshotWatcher = screenshotWatcher
        Task { await screenshotWatcher.start() }

        configureMenuBar()
    }

    private func configureMenuBar() {
        self.menuBar = MenuBarController { [weak self] action in
            guard let self else { return }
            switch action {
            case .openHistory: self.openPanel()
            case .lockNow: self.lockNow()
            case .togglePause: self.togglePause()
            case .openSettings: self.openSettings()
            case .about: self.showAbout()
            case .quit: NSApp.terminate(nil)
            }
        }

        // Global ⌥⌘V opens the same panel as the menu (previously unwired).
        GlobalHotkey.registerShowHistory { [weak self] in self?.openPanel() }
    }

    private func openPanel() {
        if let panel {
            panel.show()
            panelVM?.onAppear()
            return
        }
        guard let dbQueue, let crypto else { return }
        let query = HistoryQuery(dbQueue: dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(query: query) { [weak self] in self?.panel?.hide() }
        vm.showsAccessibilityHint = !AccessibilityPermission.isGranted
        self.panelVM = vm
        let window = PanelWindow(rootView: HistoryPanelView(viewModel: vm))
        self.panel = window
        pasteCoordinator?.rememberActiveApp()
        window.show()
    }

    private func refreshPanelIfNeeded() async {
        guard let panelVM, panel?.isVisible == true else { return }
        await panelVM.reload()
    }

    /// Starts the pasteboard poll loop. `self` is captured weakly so the running
    /// loop never keeps the delegate alive. Shared by `bootstrap()` and the
    /// resume path of `togglePause()` so both stay in sync — same weak capture and
    /// the same per-tick panel refresh.
    private func startPolling(_ poller: PasteboardPoller, coordinator: CaptureCoordinator) {
        Task {
            await poller.start { [weak self] snapshot in
                guard let self else { return }
                let frontmost = await MainActor.run { NSWorkspace.shared.frontmostApplication }
                await coordinator.handle(
                    snapshot: snapshot,
                    sourceBundleID: frontmost?.bundleIdentifier,
                    sourceAppName: frontmost?.localizedName
                )
                await self.refreshPanelIfNeeded()
            }
        }
    }

    private func lockNow() {
        panel?.hide()
        // §6.4: wipe in-memory plaintext. Bound to follow-up work alongside the FTS5 in-memory index.
    }

    private func togglePause() {
        paused.toggle()
        if paused {
            Task { [weak self] in await self?.poller?.stop() }
        } else if let poller, let coordinator {
            startPolling(poller, coordinator: coordinator)
        }
        menuBar?.updateState(itemCount: 0, paused: paused, syncStatus: paused ? "Paused" : "Up to date")
    }

    private func openSettings() {
        NSApp.activate(ignoringOtherApps: true)
        presentSettings()
        // Accessory apps often no-op the first open (activation hasn't settled) or
        // open the window behind everything. Retry next tick and pull it forward.
        DispatchQueue.main.async { [weak self] in
            self?.presentSettings()
            self?.bringSettingsWindowToFront()
        }
    }

    /// Prefer SwiftUI's captured `openSettings` action (no deprecation warning).
    /// It's only available after the Settings window has appeared once, so fall
    /// back to the AppKit selector for the first open / if it's not yet captured.
    private func presentSettings() {
        if let open = SettingsLauncher.shared.open {
            open()
        } else if #available(macOS 14, *) {
            NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
        } else {
            NSApp.sendAction(Selector(("showPreferencesWindow:")), to: nil, from: nil)
        }
    }

    private func bringSettingsWindowToFront() {
        NSApp.activate(ignoringOtherApps: true)
        // The Settings scene's window has no stable identifier across macOS
        // versions, so bring the frontmost key-capable non-panel window forward.
        if let window = NSApp.windows.first(where: { $0.canBecomeKey && !($0 is PanelWindow) }) {
            window.makeKeyAndOrderFront(nil)
        }
    }

    private func showAbout() {
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(nil)
    }

    private static func databaseDirectory() throws -> URL {
        let appSupport = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true
        )
        let dir = appSupport.appendingPathComponent("CopyNest", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
}
#endif
