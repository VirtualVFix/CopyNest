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
import os
import CopyNestCore
import CopyNestUI

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject {
    @Published var settings: AppSettings = .default

    /// Maintenance logging (the panel-open purge cadence). Same discipline as the
    /// capture logger: error TYPE only, never content or localizedDescription
    /// (CLAUDE.md §6 telemetry rule; a GRDB description can embed SQL and bound args).
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "maintenance")

    private var menuBar: MenuBarController?
    private var poller: PasteboardPoller?
    private var workspace: WorkspaceObserver?
    private var coordinator: CaptureCoordinator?
    private var store: ClipStore?
    private var dbQueue: DatabaseQueue?
    private var crypto: CryptoBox?
    private var historyQuery: HistoryQuery?
    private var searchIndex: SearchIndex?
    private var panel: PanelWindow?
    private var panelVM: HistoryPanelViewModel?
    /// Resizes the window when the panel's display mode flips (strip ↔ full). The app
    /// owns the window, so the app maps a mode to an `NSSize`; the VM/View stay window-free.
    private var displayModeObserver: AnyCancellable?
    /// Mirrors ScreenRecordingDetector.isRecording into the panel VM's mask flag.
    private var recordingMaskObserver: AnyCancellable?
    private var pasteCoordinator: PasteCoordinator?
    private var recordingDetector: ScreenRecordingDetector?
    private var screenshotWatcher: ScreenshotWatcher?
    private var paused: Bool = false
    /// Set once we've shown the Accessibility prompt this launch, so a string of failed
    /// auto-pastes doesn't pop the system dialog repeatedly.
    private var promptedAccessibilityThisSession: Bool = false
    private let loginItems = LoginItemController(manager: SMAppServiceLoginItemManager())
    private let settingsStore = SettingsStore()
    /// The paste-transform engine and its persisted config (feature-06). The engine runs off the
    /// main actor; the config holds the user scripts + per-source-app rules loaded in bootstrap.
    /// Both are nil/empty until bootstrap so a paste before launch finishes simply doesn't transform.
    private var transformEngine: TransformEngine?
    private var transformConfig: TransformConfig = .empty
    private let transformStore = TransformStore()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // LSUIElement equivalent.

        do {
            try bootstrap()
        } catch {
            NSApp.presentError(error)
        }
    }

    func update(settings: AppSettings) {
        let previousLaunchAtLogin = self.settings.launchAtLogin
        self.settings = settings
        settingsStore.save(settings)
        // Reflect a Settings-window change in an open panel live (and re-affirm a
        // popover change harmlessly). Setting it directly, not via setSettings, so
        // this push doesn't loop back through onSettingsChange.
        panelVM?.settings = settings
        Task { await poller?.updateSettings(settings) }
        Task { await coordinator?.updateSettings(settings) }
        Task { await screenshotWatcher?.updateSettings(settings) }
        // Only touch the OS login item when the flag actually changed; this method
        // fires on every settings write. reconcile is idempotent regardless.
        if settings.launchAtLogin != previousLaunchAtLogin {
            loginItems.reconcile(enabled: settings.launchAtLogin)
        }
    }

    private func bootstrap() throws {
        // Load persisted settings before building anything that reads them, so the
        // poller, coordinator, and watcher start from the user's saved values rather
        // than the in-memory defaults. The login-item flag is re-hydrated from OS
        // state below, since that registration can drift from the stored flag.
        self.settings = settingsStore.load()

        // Load the transforms config and build the engine (feature-06). Default is empty: no
        // user scripts and no rules, so JS never runs until a user adds and enables a script.
        transformConfig = transformStore.load()
        transformEngine = TransformEngine(userScripts: transformConfig.userScripts)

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
        // One query instance, reused by the panel and the paste path (same dbQueue + crypto).
        self.historyQuery = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)

        // The in-memory FTS5 search index (feature-03). Built before the coordinator,
        // which writes new captures into it; populated in the background below.
        let searchIndex = SearchIndex()
        self.searchIndex = searchIndex

        let classifier = Classifier()
        // The coordinator logs skips and store failures itself (reason + UTI types only,
        // never content); `log stream --predicate 'category == "capture"'` shows why a copy
        // wasn't stored. onSkip stays nil here (it's the test/metrics hook, not the logger).
        let coordinator = CaptureCoordinator(
            settings: settings,
            store: store,
            classifier: classifier,
            crypto: crypto,
            indexer: searchIndex,
            ocr: VisionOCRExtractor()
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

        // Report each paste write's changeCount to the poller so our own re-place isn't
        // re-captured as a duplicate top row.
        self.pasteCoordinator = PasteCoordinator(
            onPasteboardWrite: { [weak poller] count in await poller?.skipChangeCount(count) }
        )

        let recordingDetector = ScreenRecordingDetector()
        recordingDetector.start()
        self.recordingDetector = recordingDetector

        let screenshotWatcher = ScreenshotWatcher(coordinator: coordinator, settings: settings)
        self.screenshotWatcher = screenshotWatcher
        Task { await screenshotWatcher.start() }

        configureMenuBar()

        // Settings are loaded above, but the OS login-item registration is the
        // authoritative state for this one flag: the user can change it in System
        // Settings independently of the app. Read OS state INTO settings to reconcile
        // any drift, rather than forcing the stored flag onto the OS (which could
        // unregister an item the user enabled, or miss one they removed outside the app).
        settings.launchAtLogin = loginItems.isEnabled

        // Populate the search index in the background; search falls back to the
        // preview-substring predicate until it lands. Build it at launch only when the
        // panel itself is ungated; with Touch-ID-on-open set, the first build waits for
        // the first successful unlock (nothing decrypts before auth, ux #9).
        if !settings.requireTouchIDOnOpen { rebuildSearchIndexIfNeeded() }
    }

    /// Build (or rebuild after lock/degrade) the in-memory search index in the
    /// background. The entries provider runs the mask+expiry-gated decrypt loop in
    /// HistoryQuery; the panel searches via the fallback predicate until this lands.
    private func rebuildSearchIndexIfNeeded() {
        guard let searchIndex, let query = historyQuery else { return }
        Task(priority: .utility) {
            await searchIndex.rebuildIfNeeded { try await query.indexableEntries(now: Date()) }
        }
    }

    private func configureMenuBar() {
        self.menuBar = MenuBarController { [weak self] action in
            guard let self else { return }
            switch action {
            case .openHistory: self.showOrToggleStrip()
            case .lockNow: self.lockNow()
            case .togglePause: self.togglePause()
            case .openSettings: self.openSettings()
            case .about: self.showAbout()
            case .quit: NSApp.terminate(nil)
            }
        }

        // Global ⌥⌘V and the menu both run the same toggle (previously the hotkey was
        // unwired and the menu called openPanel directly).
        GlobalHotkey.registerShowHistory { [weak self] in self?.showOrToggleStrip() }
        // Global ⌃⌥⌘L panic: fires with the panel closed and CopyNest not frontmost.
        // The menu's Lock Now shares the same forceReauthOnNextOpen: true path.
        GlobalHotkey.registerPanicLock { [weak self] in self?.lockNow() }
    }

    /// The ⌥⌘V / menu matrix. Closed → open at the settings-default mode. Visible strip
    /// → expand to full (the $displayMode sub resizes the window). Visible full → re-show
    /// (raise/focus), never close: ⌥⌘V is "show me my clipboard", and close has the X,
    /// click-away, the menu, and now ⎋. The step list comes from the pure `PanelShowPolicy`
    /// so "every invocation re-targets paste and re-raises" is unit-locked.
    private func showOrToggleStrip() {
        let visible = panel?.isVisible == true
        for step in PanelShowPolicy.steps(isVisible: visible, mode: panelVM?.displayMode ?? .full) {
            switch step {
            case .rememberPasteTarget: pasteCoordinator?.rememberActiveApp()
            case .openFromClosed: openPanel()
            case .expandToFull: panelVM?.expandToFull()
            case .raise: panel?.show()
            }
        }
    }

    private func sizeWindow(for mode: PanelDisplayMode, previewPaneEnabled: Bool) {
        // The window size is a function of the PAIR: the mode (strip/full) and, on full,
        // whether the preview pane is on (ui-05). The pane never applies to the strip.
        // NSSize is a typealias for CGSize on macOS, so the constants pass straight through.
        let size: CGSize
        switch mode {
        case .strip: size = QuickStripView.stripSize
        case .full:  size = previewPaneEnabled ? QuickStripView.fullWithPaneSize
                                               : QuickStripView.fullSize
        }
        panel?.setContentSize(size, anchoredTopLeft: true)
    }

    private func sizeWindowToMode() {
        sizeWindow(for: panelVM?.displayMode ?? .full,
                   previewPaneEnabled: panelVM?.settings.previewPaneEnabled
                       ?? settings.previewPaneEnabled)
    }

    private func openPanel() {
        purgeExpiredClips()                       // metadata-only deletion; safe while locked
        let opensLocked = settings.requireTouchIDOnOpen || mustAuthenticateOnOpen
        // The post-lock rebuild moves behind the gate (the feature-03 hand-off):
        // building the index decrypts every non-secret row, which must not happen
        // before the user authenticates.
        if !opensLocked { rebuildSearchIndexIfNeeded() }
        if let panel {
            // Re-derive the mode from settings on every open-from-hidden, then size the
            // window to it BEFORE show so a quick-strip user sees the strip each fresh open
            // (the panel is built once and retained, so this re-show branch must re-pick).
            // Re-check Accessibility each open: a dev rebuild can revoke it (TCC identity
            // churn), so the one-key-paste hint must reflect the current grant, not the
            // value captured when the panel was first built.
            panelVM?.showsAccessibilityHint = !AccessibilityPermission.isGranted
            panelVM?.setLocked(opensLocked)       // locked-implies-wiped: drops last session's plaintext
            panelVM?.requestOpen()
            sizeWindowToMode()
            panel.show()
            panelVM?.onAppear()
            if opensLocked { panelVM?.requestUnlock() }   // auto-prompt; Unlock button = retry
            return
        }
        guard let query = historyQuery else { return }
        let vm = HistoryPanelViewModel(
            query: query,
            settings: settings,
            searchIndex: searchIndex,
            authGate: SystemAuthGate(),
            onClose: { [weak self] in self?.panel?.hide() },
            onSettingsChange: { [weak self] in self?.update(settings: $0) },
            onPaste: { [weak self] id, asPlainText, transform in
                self?.paste(rowID: id, asPlainText: asPlainText, transform: transform)
            },
            onPin: { [weak self] id in self?.pin(rowID: id) },
            onDelete: { [weak self] id in self?.delete(rowID: id) },
            onCopy: { [weak self] id in self?.copy(rowID: id) },
            onSetTTL: { [weak self] id, interval in self?.setTTL(rowID: id, interval: interval) },
            availableTransforms: transformConfig.availableTransforms(),
            onUnlock: { [weak self] in
                self?.mustAuthenticateOnOpen = false
                self?.rebuildSearchIndexIfNeeded()
            },
            onIdleLock: { [weak self] in self?.lockNow(forceReauthOnNextOpen: false) }
        )
        vm.showsAccessibilityHint = !AccessibilityPermission.isGranted
        vm.setLocked(opensLocked)
        // Pick the mode from settings (or full while locked) before the first show so the
        // panel appears at the right size with no resize flash.
        vm.requestOpen()
        self.panelVM = vm
        let window = PanelWindow(rootView: HistoryPanelView(viewModel: vm))
        self.panel = window
        // Every hide path funnels through PanelWindow.hide() (including the resignKey
        // click-away the app never sees), so this one hook cancels the VM's pending
        // expiry reload on every dismiss.
        window.onHide = { [weak self] in self?.panelVM?.panelDidHide() }
        // Resize whenever the (mode, pane) pair changes: strip ↔ full flips (ui-06) and
        // live preview-pane toggles (ui-05). combineLatest, not merge: the size is a
        // function of the PAIR, and reading the other half off self inside the sink would
        // hit @Published's willSet staleness (the same trap the VM's CombineLatest init
        // comment documents). The inner removeDuplicates keep the unrelated settings
        // writes update(settings:) pushes on every edit from re-emitting; dropFirst()
        // skips the subscription-time pair (the initial size is set synchronously by
        // sizeWindowToMode() before show(), exactly as today).
        displayModeObserver = vm.$displayMode.removeDuplicates()
            .combineLatest(vm.$settings.map(\.previewPaneEnabled).removeDuplicates())
            .dropFirst()
            .removeDuplicates(by: ==)
            .receive(on: RunLoop.main)
            .sink { [weak self] mode, paneOn in
                self?.sizeWindow(for: mode, previewPaneEnabled: paneOn)
            }
        // Mask rows while a screen recording is live. No dropFirst: @Published replays the
        // current value on subscription, so a panel built mid-recording starts masked
        // instead of flashing plaintext for a frame.
        recordingMaskObserver = recordingDetector?.$isRecording
            .removeDuplicates()
            .sink { [weak self] isRecording in
                self?.panelVM?.isMaskedForRecording = isRecording
            }
        // The paste target is snapshotted by showOrToggleStrip's rememberPasteTarget step
        // before this runs (and before the window takes key), so it isn't repeated here.
        sizeWindowToMode()
        window.show()
        if opensLocked { vm.requestUnlock() }     // auto-prompt; Unlock button = retry
    }

    /// Decrypt a row's full content and paste it: rewrite the system clipboard and, if
    /// auto-paste is on, synthesize ⌘V into the previously focused app. A credential is
    /// re-placed with the ConcealedType marker (set in PasteCoordinator) so it isn't
    /// re-captured. The panel hides once the paste is queued, EXCEPT when auto-paste needs
    /// the Accessibility grant we don't have: then it stays open showing the hint (a hint on
    /// a hidden panel is useless) and we prompt for the grant once per session.
    ///
    /// `transform` is non-nil for an explicit "Paste with transform" pick; when nil, a
    /// source-app rule may still apply (feature-06). The transform NEVER runs on a concealed
    /// request (the credential's original plaintext pastes, ConcealedType intact) and produces
    /// plain-text-only output; the stored clip is never touched (history keeps the original).
    private func paste(rowID: UUID, asPlainText: Bool, transform: TransformID? = nil) {
        guard let query = historyQuery, let pasteCoordinator else { return }
        let autoPaste = settings.autoPasteEnabled
        let config = transformConfig
        let engine = transformEngine
        Task { [weak self] in
            guard let request = try? await query.pasteRequest(for: rowID) else {
                // The row stopped being pasteable between render and click, usually a TTL
                // boundary (fix-02's gate returns nil rather than decrypting an expired row).
                // Reload so the stale row drops; the panel stays open and the disappearance
                // IS the feedback. No alert, no decrypt.
                await self?.refreshPanelIfNeeded()
                return
            }
            // The concealed guard is BOTH here (don't even resolve a transform for a secret) and
            // inside transformedPaste (defense in depth). Resolution precedence lives on the
            // config: explicit pick first, then a source-app rule, then none.
            var toWrite = request
            if !request.concealed, let engine,
               let picked = config.resolve(explicit: transform, bundleID: request.sourceBundleID) {
                toWrite = await engine.transformedPaste(request, transform: picked)
            }
            let result = await pasteCoordinator.paste(
                toWrite,
                // A transformed request is already plain-text-only; ⌥↩ still forces plain text here.
                mode: asPlainText ? .plainTextOnly : .fullFormats,
                autoPasteEnabled: autoPaste
            )
            guard let self else { return }
            self.panelVM?.notePasteResult(result)
            if result == .notPermitted {
                self.promptForAccessibilityOnce()
            } else {
                self.panel?.hide()
            }
        }
    }

    /// Show the system Accessibility prompt at most once per launch. Auto-paste needs the
    /// grant to synthesize ⌘V; we ask the first time it's actually missing rather than
    /// nagging at launch.
    private func promptForAccessibilityOnce() {
        guard !promptedAccessibilityThisSession else { return }
        promptedAccessibilityThisSession = true
        AccessibilityPermission.prompt()
    }

    /// Toggle a row's pinned flag, then refresh the open panel so the inline pin glyph
    /// and the pinned-DESC ordering update. Reads the row's current state from the
    /// query (single writer of truth) so the VM never has to carry the toggle. Metadata
    /// only, no decrypt. Does not hide the panel.
    private func pin(rowID: UUID) {
        guard let store, let query = historyQuery else { return }
        Task { [weak self] in
            let current = (try? await query.isPinned(rowID)) ?? false
            try? await store.setPinned(!current, id: rowID)
            await self?.refreshPanelIfNeeded()
        }
    }

    /// Delete a row and its encrypted payload (FK ON DELETE CASCADE), then refresh the
    /// open panel. Instant and irreversible (see the plan's delete decision). Does not
    /// hide the panel; the reload repoints the selection to the first surviving row.
    private func delete(rowID: UUID) {
        guard let store else { return }
        Task { [weak self] in
            try? await store.delete(id: rowID)
            await self?.searchIndex?.remove(ids: [rowID])
            await self?.refreshPanelIfNeeded()
        }
    }

    /// "Copy without pasting" (ui-07): decrypt and place on the pasteboard with the same
    /// markers as a paste (ConcealedType for secrets, source attribution, poller skip),
    /// but no app activation and no synthesized ⌘V. The nil-request branch is the same
    /// TTL-boundary feedback as paste (fix-03): the stale row drops, no alert, no decrypt.
    private func copy(rowID: UUID) {
        guard let query = historyQuery, let pasteCoordinator else { return }
        Task { [weak self] in
            guard let request = try? await query.pasteRequest(for: rowID) else {
                await self?.refreshPanelIfNeeded()
                return
            }
            await pasteCoordinator.copyToClipboard(request)
            self?.panel?.hide()
        }
    }

    /// Set (interval from NOW) or clear (nil) one row's TTL, then refresh so the TTL
    /// badge and the panel's expiry schedule re-derive from the new value. Metadata
    /// only; no decrypt, no index work (purge forwards removals when the row later dies).
    private func setTTL(rowID: UUID, interval: TimeInterval?) {
        guard let store else { return }
        Task { [weak self] in
            try? await store.setExpiry(interval.map { Date().addingTimeInterval($0) }, id: rowID)
            await self?.refreshPanelIfNeeded()
        }
    }

    /// Delete expired rows when the panel opens. recent()'s expiry filter is the
    /// visibility gate, so no panel refresh is needed here (onAppear reloads on every
    /// open anyway); this is the on-disk deletion cadence that removes the ciphertext.
    private func purgeExpiredClips() {
        guard let store else { return }
        Task { [weak self] in
            do {
                let purged = try await store.purgeExpired(now: Date())
                await self?.searchIndex?.remove(ids: purged)
            } catch {
                // A failed purge leaves expired ciphertext on disk with no other trace
                // (rows stay invisible via the query gate, so nothing looks wrong).
                Self.log.error("purgeExpired failed: \(String(describing: type(of: error)), privacy: .public)")
            }
        }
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

    /// True after a panic / Lock Now until the next successful unlock: the next panel
    /// open must authenticate even when requireTouchIDOnOpen is off ("I locked it;
    /// unlocking takes me"). Also covers a panic fired before the VM ever existed.
    private var mustAuthenticateOnOpen = false

    /// Panic (⌃⌥⌘L), the menu's Lock Now (both forceReauthOnNextOpen: true), and the
    /// idle timer (false: wipe always, re-auth only if requireTouchIDOnOpen). Order:
    /// flag, snap-hide (onHide clears revealed + schedules), VM wipe, index wipe.
    /// ocrTask is deliberately not cancelled: a late index add no-ops against the
    /// wiped index, and the encrypted attach is wanted (see the plan's decision 7).
    private func lockNow(forceReauthOnNextOpen: Bool = true) {
        if forceReauthOnNextOpen { mustAuthenticateOnOpen = true }
        panel?.hide()
        panelVM?.setLocked(true)
        // §6.4 in-memory hygiene: the search index dies with the lock. The post-unlock
        // rebuild now runs only behind the auth gate (openPanel / onUnlock).
        Task { await searchIndex?.wipe() }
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

    private var settingsWindow: NSWindow?

    private func openSettings() {
        // The SwiftUI `Settings` scene doesn't reliably surface for an .accessory
        // app: with no regular activation the window never becomes key and the open
        // action no-ops (verified: the menu fires but no window appears). Host the
        // SettingsView in our own NSWindow instead. Switch to .regular while it's up
        // so it can become key, then drop back to .accessory on close to stay a
        // menu-bar-only app.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)

        if let settingsWindow {
            settingsWindow.makeKeyAndOrderFront(nil)
            return
        }

        let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsRoot(delegate: self)))
        window.title = "CopyNest Settings"
        window.styleMask = [.titled, .closable, .miniaturizable]
        window.isReleasedWhenClosed = false
        window.center()
        self.settingsWindow = window
        restoreAccessoryPolicyWhenSettingsCloses(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// The willClose observer for the (reused) Settings window. Registered once when
    /// the window is first created and intentionally never removed: the window lives
    /// for the app's lifetime (isReleasedWhenClosed = false). The previous shape
    /// removed it inside the handler via a mutable `token` local, which was both the
    /// Swift 6 Sendable warning and a bug: after the first close the observer was
    /// gone, so later Settings closes left the .regular policy (lingering Dock icon).
    private var settingsCloseObserver: NSObjectProtocol?

    /// Drops back to .accessory once the Settings window closes so the app doesn't
    /// keep a Dock icon. Self-free closure (only touches NSApp) to stay clear of
    /// Swift 6 capture rules; the window is reused, not recreated.
    private func restoreAccessoryPolicyWhenSettingsCloses(_ window: NSWindow) {
        settingsCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { _ in
            MainActor.assumeIsolated { _ = NSApp.setActivationPolicy(.accessory) }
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
