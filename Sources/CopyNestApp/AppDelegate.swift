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

    /// Folder-grant diagnostics: which branch the "Grant Access…" flow takes and whether the
    /// freshly picked bookmark verifies as readable. Metadata only (a folder UUID + booleans),
    /// never a path or content, so it's safe to leave in. Pairs with the watcher's
    /// "folder-access" log so one run localizes a stuck access-lost notice to grant vs. notify.
    private static let grantLog = Logger(subsystem: "ai.copynest.CopyNest", category: "folder-access")

    private var menuBar: MenuBarController?
    private var poller: PasteboardPoller?
    private var workspace: WorkspaceObserver?
    private var coordinator: CaptureCoordinator?
    private var store: ClipStore?
    private var dbQueue: DatabaseQueue?
    private var crypto: CryptoBox?
    /// feature-16: the metadata-only activity-log store + the AppLog shim the capture/watcher/VM/
    /// security/settings paths write to. Built in bootstrap; the onLog seam and the AppLog both feed
    /// `logStore`. Never carries clipboard content.
    private var logStore: LogStore?
    private var appLog: AppLog?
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
    /// ui-12: the single live-notice center the menu bar + panel observe. Owned here; the
    /// capture coordinator and screenshot watcher post into it via their callbacks.
    private var noticeCenter: NoticeCenter?
    /// Mirrors the center's current notice (permission outranks advisory) into the panel VM
    /// and re-badges the menu bar, like recordingMaskObserver.
    private var noticeObserver: AnyCancellable?
    private var paused: Bool = false
    /// Tracks the last recording state we logged, so the mask observer logs only real flips
    /// (feature-16), not the @Published replay on panel build.
    private var lastLoggedRecordingState: Bool = false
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

    // Update notes (ui-10). The loader reads the bundled release-notes.json once (Bundle.module
    // in production); the store holds the lastSeenVersion marker the launch check advances. The
    // window is built once and retained, like the Settings window.
    private let updateNotesStore = UpdateNotesStore()
    private let releaseNotes = ReleaseNotesLoader()
    private var whatsNewWindow: NSWindow?
    // The custom About window + the bundled-license Acknowledgements reader (ui-11). Each is built
    // once, retained, and flips .regular while up; each gets its OWN close observer so closing one
    // can't clobber another's .accessory restore (the ui-10 Dock-icon bug).
    private var aboutWindow: NSWindow?
    private var aboutCloseObserver: NSObjectProtocol?
    private var acknowledgementsWindow: NSWindow?
    private var acknowledgementsCloseObserver: NSObjectProtocol?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory) // LSUIElement equivalent.

        do {
            try bootstrap()
        } catch {
            NSApp.presentError(error)
        }
    }

    func update(settings: AppSettings) {
        let previous = self.settings
        let previousLaunchAtLogin = previous.launchAtLogin
        self.settings = settings
        settingsStore.save(settings)
        // feature-16: the single persist choke point logs every changed field, metadata only. Launch
        // hydration sets self.settings directly (not through here), so only real user edits log.
        for message in settings.changeMessages(since: previous) {
            appLog?.info("settings", message)
        }
        // Reflect a Settings-window change in an open panel live (and re-affirm a
        // popover change harmlessly). Setting it directly, not via setSettings, so
        // this push doesn't loop back through onSettingsChange.
        panelVM?.settings = settings
        Task { await poller?.updateSettings(settings) }
        Task { await screenshotWatcher?.updateSettings(settings) }
        // Only touch the OS login item when the flag actually changed; this method
        // fires on every settings write. reconcile is idempotent regardless.
        if settings.launchAtLogin != previousLaunchAtLogin {
            loginItems.reconcile(enabled: settings.launchAtLogin)
        }
        // Turning the recording mask off makes Screen Recording permission moot: clear a pending
        // screenRecordingNeeded notice rather than leaving a stuck action-needed badge for a
        // feature the user just disabled. resolvePermissionNotice no-ops if the notice isn't live.
        if previous.maskWhileRecording && !settings.maskWhileRecording {
            resolvePermissionNotice(.screenRecordingNeeded, log: "Recording mask off; screen-recording notice cleared")
        }
        // fix-10 review finding 2 (F3 generalizes it): requireTouchIDOnOpen feeds popoverIsLocked's
        // predicate directly, and secretMaskStyle feeds the popover's own row rendering the same
        // way. Toggling either without re-feeding would leave a stale popover model (pre-toggle
        // plaintext previews, an unlit badge, or bullets drawn in the OLD style) sitting until the
        // next capture or popover open.
        if previous.requireTouchIDOnOpen != settings.requireTouchIDOnOpen
            || previous.secretMaskStyle != settings.secretMaskStyle {
            refreshMenuBarCount()
        }
        // feature-17 R4 / F2a: the coordinator update and any style-change purge are sequenced into
        // ONE ordered flow (SecretMaskPolicy.applyStyleChange) instead of two independent
        // fire-and-forget tasks -- a purge that raced ahead of the coordinator actually seeing the
        // new style could otherwise let a stale in-flight capture re-store fragments under the old
        // style AFTER the purge ran. A partial-to-partial or hideAll -> partial change purges
        // nothing (R3.5/R4.3-4); only a partial -> hideAll transition does.
        Task { [weak self] in
            guard let self else { return }
            let outcome = await SecretMaskPolicy.applyStyleChange(
                old: previous.secretMaskStyle,
                new: settings.secretMaskStyle,
                updateCoordinator: { await self.coordinator?.updateSettings(settings) },
                clearStoredFragments: { try await self.store?.clearMaskFragments() }
            )
            switch outcome {
            case .notApplicable:
                break
            case .purged:
                // Fact-only (feature-16): never a count or any content.
                self.appLog?.info("security", "Mask fragments cleared")
            case .purgeFailed:
                // F4: distinct from the success line above -- a swallowed `try?` used to log
                // "cleared" even when the purge threw, hiding a real storage failure.
                self.appLog?.error("security", "Mask fragments clear FAILED")
            }
        }
    }

    /// Bug E: a permission the user may have just granted (in our prompt or in System Settings)
    /// should clear its notice without needing a panel reopen. macOS calls this on every app
    /// activation, so re-check OS truth and resolve a now-satisfied permission notice here. The
    /// probe is read-only (no prompt, no content read).
    func applicationDidBecomeActive(_ notification: Notification) {
        guard noticeCenter?.contains(kind: .screenRecordingNeeded) == true,
              recordingDetector?.isScreenRecordingGranted() == true else { return }
        resolveScreenRecordingGranted(log: "Screen recording granted")
    }

    /// Clear the screen-recording notice now the OS reports it granted, and engage the mask detector
    /// if a panel is currently visible. We only start the detector's timer when there's a panel to
    /// mask: starting it with no panel open would leave a timer running with no `onHide` to stop it
    /// (the panel-open path, attemptStartRecordingDetector, starts it normally otherwise). Idempotent.
    private func resolveScreenRecordingGranted(log: String) {
        resolvePermissionNotice(.screenRecordingNeeded, log: log)
        if panel?.isVisible == true { recordingDetector?.start() }
    }

    private func bootstrap() throws {
        // ui-15 invariant: applicationDidFinishLaunching must bring up the menu bar, poller (detect-
        // only: changeCount + types() never prompt), and stores with NO TCC-triggering call. The
        // clipboard read is deferred (the coordinator skips .ask as .accessUndecided), and the
        // recording-mask detector is NOT started here (it preflights + starts on first panel open).
        // Do not add a launch-time content read or a recordingDetector.start() back into this path.
        //
        // Load persisted settings before building anything that reads them, so the
        // poller, coordinator, and watcher start from the user's saved values rather
        // than the in-memory defaults. The login-item flag is re-hydrated from OS
        // state below, since that registration can drift from the stored flag.
        //
        // fix-17: loadReporting() (not the plain load()) so a corrupt blob or a corrupt field
        // within it is visible instead of silent. The report is metadata-only (field names, never
        // a value); it is posted as one advisory notice + one log line once noticeCenter/appLog
        // exist, further down.
        let settingsLoad = settingsStore.loadReporting()
        self.settings = settingsLoad.settings

        // Load the transforms config and build the engine (feature-06). Default is empty: no
        // user scripts and no rules, so JS never runs until a user adds and enables a script.
        transformConfig = transformStore.load()
        transformEngine = TransformEngine(userScripts: transformConfig.userScripts)

        let keyStore = MasterKeyStoreFactory.make()
        Self.log.info("key store: \(String(describing: type(of: keyStore)), privacy: .public)")
        // fix-21 C3/F6: loadOrCreateReporting(), not the plain loadOrCreate(), so the launch log
        // line below can be truthful about what actually unwrapped the key (the type-check it
        // replaces lied on a software-fallback launch: it named the FACTORY's selection, not the
        // provenance). The report also carries the DP-migration-deferred events.
        let keyReport = try keyStore.loadOrCreateReporting()
        let crypto = CryptoBox(key: keyReport.key, keyID: keyReport.keyID)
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

        // feature-16: the metadata-only activity log over the shared queue (the v3 app_log table).
        // The policy is build-keyed (DEBUG ~2000/90d down to .debug; RELEASE ~500/30d floored at
        // .info). The AppLog shim forwards each app-action line to the store off the caller's path.
        let logStore = LogStore(dbQueue: store.dbQueue, policy: .current)
        self.logStore = logStore
        let appLog = AppLog { entry in Task { await logStore.append(entry) } }
        self.appLog = appLog
        // One "Database migrated (vN)" per migration that ran this launch (empty on a no-op launch).
        store.appliedMigrationsThisLaunch.forEach { appLog.info("maintenance", "Database migrated (\($0))") }
        // Which key store actually unwrapped the master key (metadata only, never the key), from
        // TRUE provenance now (fix-21 C4), not the factory-type inference that lied on a fallback
        // launch (a signed-but-degraded SE store still reported "(Secure Enclave)" before this).
        let provenanceText: String
        switch keyReport.provenance {
        case .secureEnclave: provenanceText = "(Secure Enclave)"
        case .software: provenanceText = "(software)"
        case .softwareFallback(let status): provenanceText = "(software fallback from Secure Enclave, status \(status))"
        }
        appLog.info("security", "Master key unwrapped \(provenanceText)")
        // fix-21 C3: the DP-migration-deferred log line -- .info, metadata only (role + OSStatus),
        // self-heals by retry next launch. Expected steady state of every unsigned dev run.
        for event in keyReport.events {
            switch event {
            case .dpMigrationDeferred(let role, let status):
                appLog.info("security", "Data-protection migration deferred (\(role) key, status \(status)); will retry next launch")
            }
        }

        // fix-26: self-heals a partial->hideAll fragment purge (applyStyleChange, in update(settings:))
        // that threw or never ran because the app quit before its fire-and-forget Task landed. Unlike
        // that settings-time purge, firing this one-shot is safe: reconcileStoredFragmentsAtLaunch is
        // idempotent (a clean table is a no-op UPDATE) and re-runs every launch, so a lost race here
        // just gets caught next time instead of leaving stale plaintext fragments at rest forever.
        Task { [style = settings.secretMaskStyle] in
            let outcome = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
                style: style,
                clearStoredFragments: { try await store.clearMaskFragments() }
            )
            switch outcome {
            case .notApplicable, .swept(changed: false):
                break
            case .swept(changed: true):
                appLog.info("security", "Mask fragments cleared at launch")
            case .sweepFailed:
                appLog.error("security", "Mask fragments clear FAILED at launch")
            }
        }

        // The in-memory FTS5 search index (feature-03). Built before the coordinator,
        // which writes new captures into it; populated in the background below.
        let searchIndex = SearchIndex()
        self.searchIndex = searchIndex

        // ui-12: one notice center, created before the coordinator/watcher so their callbacks
        // can post into it. It reads/writes settings through closures so Core never imports the
        // store; mutate persists via update(settings:), which also re-feeds the capture pipeline.
        let noticeCenter = NoticeCenter(
            settings: { [weak self] in self?.settings ?? .default },
            mutate: { [weak self] transform in
                guard let self else { return }
                var updated = self.settings
                transform(&updated)
                self.update(settings: updated)
            }
        )
        self.noticeCenter = noticeCenter
        // feature-16: the center fires a metadata-only event on every post/transition/action; persist
        // it to the activity log. The entry is STAMPED SYNCHRONOUSLY here (onLog runs on the main
        // actor in post order) so near-simultaneous transitions keep their order even though each
        // append rides its own Task. The event carries a UserNotice (metadata only by construction),
        // never clipboard content.
        noticeCenter.onLog = { event in
            let entry = LogStore.makeEntry(for: event, now: Date())
            Task { await logStore.append(entry) }
        }
        // fix-21 D: the non-suppressible standing-downgrade advisory, posted at most once per
        // launch. `#if DEBUG` at this single site: release posts strictly MORE than DEBUG (the
        // no-debug-weakening rule is satisfied, not bent), and the DEBUG arm silences only a
        // notice about the unconditional dev-loop steady state (the permanent SE key always
        // returns -34018 under swift test/make run) -- the provenance LOG line above still fires
        // in both configurations.
        #if DEBUG
        let isDebugBuild = true
        #else
        let isDebugBuild = false
        #endif
        if secureEnclaveFallbackNoticeShouldPost(provenance: keyReport.provenance, isDebugBuild: isDebugBuild) {
            noticeCenter.post(.secureEnclaveFallback())
        }

        // fix-21 B5: the decrypt-failure sink, feature-16's standard shape -- one appLog.error line
        // (the unmuteable audit trail: it fires every pass, mute or not) and one coalescing
        // noticeCenter.post (dropped by shouldPresent if the user suppressed the advisory kind).
        // HistoryQuery is an actor; setFailureSink hops there once. historyQuery/noticeCenter/appLog
        // are already set on self by this point, so the closure's lazy self? lookups are safe.
        //
        // Fable-review FIX C: plan B4 decided the up-to-5 itemIDs and the distinct mismatch keyIDs stay
        // in the LOG channel (row metadata, not content -- the log is the audit trail); the NOTICE stays
        // count-only (unchanged, no pin weakened). This line renders both so the code matches the plan.
        if let historyQuery {
            Task { [weak self] in
                await historyQuery.setFailureSink { summary in
                    Task { @MainActor in
                        guard let self else { return }
                        self.appLog?.error(
                            "security",
                            "decrypt failures observed: \(summary.newRowCount) new "
                                + "(keyMismatch=\(summary.perClass[.keyMismatch] ?? 0), "
                                + "authFailure=\(summary.perClass[.authFailure] ?? 0), "
                                + "corruptPayload=\(summary.perClass[.corruptPayload] ?? 0)), "
                                + "staleKeyIDMetadata=\(summary.staleKeyIDCount), "
                                + "itemIDs=[\(summary.itemIDs.map(\.uuidString).joined(separator: ", "))], "
                                + "mismatchKeyIDs=[\(summary.mismatchKeyIDs.map(\.uuidString).joined(separator: ", "))]"
                        )
                        if summary.newRowCount > 0 {
                            self.noticeCenter?.post(.decryptFailure(count: summary.newRowCount))
                        }
                    }
                }
            }
        }

        // Re-badge the menu bar (from the Active slice) and refresh the panel banner (from the
        // Listed slice) whenever the entries change. $entries replays its current value on subscribe.
        noticeObserver = noticeCenter.$entries
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.panelVM?.listedNotices = self.noticeCenter?.listed ?? []   // Active ∪ Snoozed
                self.refreshMenuBarCount()                                       // feeds badge + listed + inbox
            }

        // fix-17: a security-relevant settings fallback (a corrupt blob, or a corrupt field within
        // it) gets exactly ONE advisory notice, never silence and never one per field. This writes
        // two metadata-only log lines, not one: the explicit line below, and the standard
        // notice-trail entry noticeCenter.onLog appends for every post. `SettingsResetNotice.mapping`
        // is the pure, unit-tested decision; this is the thin caller. A clean load or a cosmetic-only
        // fallback (e.g. rowDensity) maps to nil, so nothing is posted or logged.
        if let (notice, logMessage) = SettingsResetNotice.mapping(for: settingsLoad.report) {
            noticeCenter.post(notice)
            appLog.info("security", logMessage)
        }

        let classifier = Classifier()
        // The coordinator logs skips and store failures itself (reason + UTI types only, never
        // content). onSkip forwards an oversize skip to the notice center as the req-3 advisory;
        // onFailure forwards a non-size failure as the req-4 action-needed notice. Both hop to
        // the main actor (the coordinator is an actor) before touching the @MainActor center.
        let coordinator = CaptureCoordinator(
            settings: settings,
            store: store,
            classifier: classifier,
            crypto: crypto,
            indexer: searchIndex,
            ocr: VisionOCRExtractor(),
            appLog: appLog,
            onSkip: { [weak self] reason, _ in
                switch reason {
                case .oversizedImage:  Task { @MainActor in self?.postOversizeNotice() }
                case .oversizedText:   Task { @MainActor in self?.postOversizedTextNotice() }
                case .accessUndecided: Task { @MainActor in self?.noticeCenter?.post(.clipboardAccessNeeded()) }
                default: break
                }
            },
            onFailure: { [weak self] failure, _ in
                Task { @MainActor in self?.postCaptureFailureNotice(failure) }
            },
            // Every committed capture (fresh insert or dedup-bump, from any path) refreshes the
            // open panel + header count and pulses the icon. Replaces the old count-grew guess.
            onCapture: { [weak self] category in
                Task { @MainActor in await self?.handleCaptureCommitted(category: category) }
            },
            // ui-15: the .ask-blocked -> usable flip (a flip to any proceed state -- .allow,
            // .systemDefault, .unknown -- or an explicit .deny). Resolve the pending
            // clipboardAccessNeeded notice and log the transition, once, metadata only.
            onClipboardAccessResolved: { [weak self] in
                Task { @MainActor in
                    self?.resolvePermissionNotice(.clipboardAccessNeeded, log: "Clipboard access resolved, capture unblocked")
                }
            }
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

        // fix-13 D5: register the self-write with the poller BEFORE the synchronous pasteboard
        // write (onBeforePasteboardWrite -> beginSelfWrite), then confirm its changeCount after
        // (onPasteboardWrite -> endSelfWrite), so no poll tick can land in between and re-capture
        // our own re-place as a duplicate top row.
        self.pasteCoordinator = PasteCoordinator(
            onBeforePasteboardWrite: { [weak poller] in await poller?.beginSelfWrite() },
            onPasteboardWrite: { [weak poller] count in await poller?.endSelfWrite(count) }
        )
        // fix-09 S2: hide the panel just before the synthesized ⌘V. The nonactivating panel
        // holds key focus without activating CopyNest, so a keystroke posted while it is up
        // lands in the panel (beep), not the target app. The coordinator fires this only when
        // a keystroke will actually be sent, so the .notPermitted hint keeps the panel open.
        // The isVisible guard keeps a popover-initiated paste (panel built but hidden) from
        // re-running panelDidHide and re-arming the idle lock for nothing.
        self.pasteCoordinator?.onBeforeKeystroke = { [weak self] in
            guard let panel = self?.panel, panel.isVisible else { return }
            panel.hide()
        }

        let recordingDetector = ScreenRecordingDetector()
        self.recordingDetector = recordingDetector
        // ui-15: do NOT start the detector here. Starting it reads CGWindowList, which can trip the
        // Screen Recording prompt at launch. The mask only matters while the panel is visible, so the
        // detector starts on first panel open (attemptStartRecordingDetector), gated by a no-prompt
        // preflight. The window stays hidden from capture via sharingType = .none regardless
        // (design.md §6.5 layer 1), so deferring the detector never exposes panel content.
        if settings.maskWhileRecording && !recordingDetector.isScreenRecordingGranted() {
            appLog.info("permissions", "Started dormant: screen recording not granted")
        }
        if #available(macOS 15.4, *), SystemPasteboardSnapshot().pasteboardAccess == .ask {
            appLog.info("permissions", "Started dormant: clipboard access undecided")
        }

        let screenshotWatcher = ScreenshotWatcher(
            coordinator: coordinator,
            settings: settings,
            onNotice: { [weak self] notice in
                Task { @MainActor in self?.noticeCenter?.post(notice) }
            },
            // The watcher is the authority on folder access: it clears its own access-lost notice
            // once a folder is readable again, dropped, or capture is turned off, so the notice
            // never lingers past the condition that raised it.
            onResolveNotice: { [weak self] folderID in
                Task { @MainActor in
                    self?.noticeCenter?.resolvePermission(id: UserNotice.watchedFolderAccessLostID(folderID: folderID))
                }
            },
            appLog: appLog
        )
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

        // Seed the menu-bar header with the real count at launch (metadata-only, no decrypt),
        // fixing the "0 items" header against a populated DB. The first feed leaves
        // lastKnownCount set, so no spurious capturing pulse fires for the launch seed.
        refreshMenuBarCount()

        // feature-16 lifecycle: one launch line per session (+ the build), and in DEBUG a line
        // listing which escape hatches are live, so a debug session records exactly what was enabled.
        // The two flags: the only #if DEBUG capture-protection opt-in (ScreenCapturePolicy) and the
        // Apple pasteboard-privacy developer preview (CLAUDE.md §5).
        let versionLine = AboutCopy.versionLine(
            short: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        )
        #if DEBUG
        appLog.info("lifecycle", "Launched \(versionLine) · debug")
        let captureOptIn = ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? "ON" : "off"
        let pasteboardPreview = UserDefaults.standard.bool(forKey: "EnablePasteboardPrivacyDeveloperPreview") ? "ON" : "off"
        appLog.debug("lifecycle", "Debug flags: screen-capture opt-in \(captureOptIn), pasteboard-privacy preview \(pasteboardPreview)")
        #else
        appLog.info("lifecycle", "Launched \(versionLine)")
        #endif

        // Decide whether to pop the What's New notes, badge, or silently advance the marker
        // (ui-10). Runs last in bootstrap, after the menu is up; re-feeds the menu bar itself.
        runUpdateNotesCheckAtLaunch()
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
            case .lockNow: self.lockNow(reason: .menu)
            case .togglePause: self.togglePause()
            case .toggleScreenshotCapture: self.toggleScreenshotCapture()
            case .openSettings: self.openSettings()
            case .about: self.showAbout()
            case .quit: NSApp.terminate(nil)
            case .pasteClip(let id): self.pasteClip(id: id)
            case .whatsNew: self.showWhatsNew()
            }
        }
        // Refresh the count + last-clip model just before the popover opens, so a capture that
        // landed while the menu sat idle is reflected (the count feed also runs on every capture).
        // Also remember the paste target NOW (the click moment): the previously-focused app is
        // still frontmost, so a one-tap Paste auto-pastes into it, not a stale target. Mirrors
        // the panel's PanelShowPolicy.rememberPasteTarget; rememberActiveApp ignores our own pid.
        //
        // fix-10 (Decision 3, root cause F4): probe the recording detector FIRST. The detector
        // only runs while the panel is visible (start on show, stop on hide), so a popover-only
        // session would otherwise read a stopped detector's stale last-known state. A one-shot
        // preflight-gated probe is cheap enough to run at every popover open instead of managing
        // a second lifecycle for a surface that's up for a few seconds.
        self.menuBar?.onPopoverWillShow = { [weak self] in
            self?.recordingDetector?.probeNow()
            // fix-11 D9: popover.isShown is still false at this instant (will-show, not shown
            // yet), so the visibility gate needs the override -- without it this very feed would
            // read as "closed" and fetch nothing.
            self?.refreshMenuBarCount(popoverOpening: true)
            self?.pasteCoordinator?.rememberActiveApp()
        }
        // ui-18: the popover inbox + fallback-menu actions route through the same per-notice handler
        // the panel banner uses; a menu title click opens the popover focused on that notice.
        self.menuBar?.onNoticeAction = { [weak self] action, notice in self?.handleNoticeAction(action, on: notice) }
        self.menuBar?.onNoticeOpen = { [weak self] notice in self?.handleNoticeOpen(notice) }

        // Global ⌥⌘V and the menu both run the same toggle (previously the hotkey was
        // unwired and the menu called openPanel directly).
        GlobalHotkey.registerShowHistory { [weak self] in self?.showOrToggleStrip() }
        // Global ⌃⌥⌘L panic: fires with the panel closed and CopyNest not frontmost.
        // The menu's Lock Now shares the same forceReauthOnNextOpen: true path.
        GlobalHotkey.registerPanicLock { [weak self] in self?.lockNow(reason: .panic) }
    }

    /// The one popover-lock predicate, read on the main actor from the live VM + auth settings.
    /// Shared by the feed gate (`refreshMenuBarCount`) and the paste route (`pasteClip`,
    /// Decision 2); the pure, unit-tested decision lives in `PopoverLockPolicy`.
    private var popoverIsLocked: Bool {
        PopoverLockPolicy.isLocked(
            vmIsLocked: panelVM?.isLocked ?? false,
            mustAuthenticateOnOpen: mustAuthenticateOnOpen,
            requireTouchIDOnOpen: settings.requireTouchIDOnOpen
        )
    }

    /// Refresh the menu-bar header count + popover model from the current store/VM state. The
    /// count is the metadata-only HistoryQuery.count (no decrypt); the recent clips are the
    /// newest VISIBLE rows from the SAME gated recent() read the panel uses (each preview is
    /// already empty for a secret). Fed on launch, after every capture (via
    /// handleCaptureCommitted), and on popover-open. The capturing pulse is fired separately by
    /// the capture-commit hook.
    ///
    /// fix-10: `PopoverLockPolicy` is the ONE lock predicate (locked VM, a pending re-auth, or
    /// requireTouchIDOnOpen itself) -- locked collapses the fetch to `LIMIT 0` (zero decrypts,
    /// `HistoryQuery.recent` only decrypts a row it actually fetches) and feeds `isLocked: true`,
    /// so the popover renders its locked placeholder instead of previews (root causes F1, F3).
    ///
    /// fix-11 D9: the fetch also collapses to `LIMIT 0` while the popover is CLOSED, so a capture
    /// landing while nobody is looking at it no longer decrypts previews for a surface nobody can
    /// see. `popoverOpening` covers the one instant `MenuBarController.isPopoverShown` is still
    /// false (will-show); every other caller reads the live flag via the default `false`.
    private func refreshMenuBarCount(popoverOpening: Bool = false) {
        guard let query = historyQuery else { return }
        let locked = popoverIsLocked
        let popoverVisible = popoverOpening || menuBar?.isPopoverShown == true
        let recentLimit = PopoverLockPolicy.recentFetchLimit(
            isLocked: locked, popoverVisible: popoverVisible, configured: settings.menuRecentItemCount
        )
        Task { [weak self] in
            let now = Date()
            let count = (try? await query.count(now: now)) ?? 0
            // A 0 limit (locked, or the user hid the menu's recent list) is a cheap SQL
            // LIMIT 0 -> [], no guard.
            let recent = (try? await query.recent(limit: recentLimit, now: now)) ?? []
            guard let self else { return }
            // fix-10 review finding 1: re-derive at delivery, not just at enqueue -- two feeds can
            // race (capture-commit vs. panic lockNow), and OR-ing in the live state means a lock
            // that lands mid-flight always wins over a stale pre-lock delivery.
            let lockedNow = locked || self.popoverIsLocked
            // fix-11 review finding 3: re-derive VISIBILITY at delivery too, the same way lock is
            // re-derived above -- `popoverVisible` (used only to pick `recentLimit` before this
            // Task started) can go stale if the user closes the popover while the fetch is in
            // flight; without this re-check a feed that was visible at enqueue would still
            // deliver decrypted previews into a model nobody can see anymore.
            let visibleNow = self.menuBar?.isPopoverShown == true
            self.menuBar?.updateState(
                itemCount: count,
                paused: self.paused,
                syncStatus: self.paused ? "Paused" : "Up to date",
                isLocked: lockedNow,
                recentClips: (lockedNow || !visibleNow) ? [] : recent,
                isMaskedForRecording: self.recordingDetector?.isRecording ?? false,
                // Bug G: the popover switch reflects whether ANY screenshot capture is active.
                screenshotCaptureEnabled: self.settings.captureClipboardImages || self.settings.screenshotAutoCaptureEnabled,
                // feature-17 R7: popover parity with the panel, fed from the live settings same as
                // screenshotCaptureEnabled above.
                secretMaskStyle: self.settings.secretMaskStyle,
                cloudStatusText: self.panelVM?.cloudStatusText ?? "Synced",
                updateAvailable: self.hasUnseenUpdateNotes,
                listedNotices: self.noticeCenter?.listed ?? [],   // fallback-menu rows
                inbox: self.noticeCenter?.inbox ?? [],            // popover Inbox
                badgeSeverity: self.noticeCenter?.badgeSeverity   // icon badge (Active-only, unchanged)
            )
        }
    }

    // MARK: - User notifications (ui-12)

    /// An image over the cap was skipped: post the req-3 advisory. Metadata only (the cap), and
    /// suppressed kinds are dropped inside the center, so a muted advisory never reappears.
    private func postOversizeNotice() {
        noticeCenter?.post(.oversizedImage(limitBytes: settings.maxImageBytes))
    }

    /// fix-19: a text-only clip whose every representation was over the inline-text cap. Same
    /// metadata-only shape as `postOversizeNotice`, keyed off `maxInlineTextBytes` instead.
    private func postOversizedTextNotice() {
        noticeCenter?.post(.oversizedText(limitBytes: settings.maxInlineTextBytes))
    }

    /// A capture failed for a non-size reason: post the req-4 action-needed notice (no mute).
    private func postCaptureFailureNotice(_ failure: CaptureCoordinator.CaptureFailure) {
        let reason: CaptureFailureReason = failure == .storeWriteFailed ? .storeWrite : .unreadable
        noticeCenter?.post(.captureFailed(reason: reason))
    }

    /// One handler for every notice surface (popover inbox, fallback menu, panel banner), so they
    /// stay in lockstep. ui-18 carries the SPECIFIC notice the button belongs to, so Later/✕/suppress
    /// and the folder actions act on exactly that notice, not a single "current" winner. feature-15
    /// split the old combined hide path: `.later` is snooze (badge clears, stays listed), `.dismiss`
    /// is the ✕ close (leaves listed, stays in the inbox). suppress reads `notice.kind`, but only the
    /// advisory kind ever offers that button, and the Core guard rejects a permission kind regardless.
    private func handleNoticeAction(_ action: NoticeAction, on notice: UserNotice) {
        guard let noticeCenter else { return }
        switch action {
        case .raiseLimit:
            noticeCenter.noteAction(.raiseLimit, on: notice)
            openSettings()   // the cap lives in Settings ▸ Capture
        case .disableCapture:
            noticeCenter.disableClipboardImageCapture()
        case .suppressAdvisory:
            noticeCenter.suppress(notice.kind)   // advisory-only; the guard rejects a permission kind
        case .later:
            noticeCenter.snooze(notice)
        case .dismiss:
            noticeCenter.dismiss(notice)
        case .grantFolderAccess:
            Task { await grantWatchedFolderAccess(notice) }
        case .stopWatchingFolder:
            stopWatchingFolderFromNotice(notice)
        case .disableFolderWatching:
            noticeCenter.disableFolderWatching()
        case .reviewPermissions:
            noticeCenter.noteAction(.reviewPermissions, on: notice)
            openSettings(to: .permissions)            // ui-13 deep-link seam
        case .grantClipboardAccess:
            noticeCenter.noteAction(.grantClipboardAccess, on: notice)
            requestClipboardAccessOnce()
        case .openScreenRecordingSettings:
            noticeCenter.noteAction(.openScreenRecordingSettings, on: notice)
            requestOrOpenScreenRecording()
        }
    }

    /// The "Grant access…" action on the screen-recording notice. Trigger the in-process grant
    /// first: CGRequestScreenCaptureAccess() shows the system prompt AND registers the app in the
    /// Screen Recording TCC list. If it grants, start the mask detector and resolve the notice at
    /// once. If it can't (already denied, so macOS won't re-prompt), fall back to the System Settings
    /// deep-link -- and now the app is listed there, so the toggle is actionable; the
    /// applicationDidBecomeActive re-check clears the notice when the user returns. Replaces the old
    /// settings-only deep-link, which neither granted nor surfaced the app (the user's bug report).
    private func requestOrOpenScreenRecording() {
        if recordingDetector?.requestAccess() == true {
            resolveScreenRecordingGranted(log: "Screen recording granted")   // clear the notice, mask if a panel is up
            return
        }
        if let url = URL(string: PermissionsViewModel.screenRecordingURL) {
            NSWorkspace.shared.open(url)
        }
    }

    /// The user clicked "Grant access…": perform ONE user-initiated pasteboard read so the macOS
    /// pasteboard-privacy prompt appears at a moment the user expects it (they asked for it). This is
    /// the ONLY place CopyNest reads pasteboard CONTENT before accessBehavior is .alwaysAllow, and it
    /// is strictly in response to the user's click (the consent gesture). We read and discard; we
    /// store nothing. After the user picks "Always Allow", the next copy's capture tick sees .allow,
    /// reads + stores normally, and the coordinator's resolve seam clears the notice.
    private func requestClipboardAccessOnce() {
        if #available(macOS 15.4, *) {
            _ = NSPasteboard.general.string(forType: .string)
        }
    }

    /// A click on a notice (a banner body or a fallback-menu title) opens the popover focused on it
    /// WITHOUT changing its state: the badge stays lit, it stays listed. `noteOpened` logs the open;
    /// `openPopover(focusing:)` scrolls/highlights to it. Opening is never a dismissal.
    private func handleNoticeOpen(_ notice: UserNotice) {
        noticeCenter?.noteOpened(notice)
        menuBar?.openPopover(focusing: notice.id)
    }

    /// The folder id a watched-folder-access notice carries, or nil for any other kind. The folder
    /// actions read this off the SPECIFIC notice the button belongs to, so with two folders lost
    /// each banner's Grant/Stop targets its own folder (the latent bug the old "last listed folder
    /// notice" lookup had).
    private func folderID(from notice: UserNotice) -> UUID? {
        if case .watchedFolderAccessLost(let folderID, _) = notice.detail { return folderID }
        return nil
    }

    /// "Grant Access…": re-run the directory picker, re-bookmark, and replace the folder's stale
    /// bookmark in settings (same id). update(settings:) restarts the watcher. We then confirm the
    /// new bookmark is actually usable (FolderAccess.isAccessible: resolves + scope activates + the
    /// directory lists, the same capability test the watcher uses so they can't disagree). On
    /// success we clear the notice here rather than waiting on the watcher's async reconcile. On
    /// failure access genuinely didn't take: we keep the notice and show an error, so the button
    /// never reads as a silent no-op (the user's recurring complaint).
    @MainActor
    private func grantWatchedFolderAccess(_ notice: UserNotice) async {
        guard let folderID = folderID(from: notice) else {
            Self.grantLog.info("grant: notice carries no folder id; nothing to grant")
            return
        }
        // The folder was removed from settings since the notice posted (e.g. via Settings): the
        // notice is stale, so clear it rather than prompt a picker that would resurrect a folder
        // the user dropped.
        guard settings.watchedFolders.contains(where: { $0.id == folderID }) else {
            Self.grantLog.info("grant: folder \(folderID, privacy: .public) gone from settings; resolving stale notice")
            noticeCenter?.resolve(notice)
            return
        }
        guard let url = await FolderAccess.presentPicker(
            message: "Choose the folder again so CopyNest can resume capturing screenshots from it."
        ) else {
            Self.grantLog.info("grant: folder \(folderID, privacy: .public) picker cancelled; notice kept")
            return
        }
        guard let bookmark = try? FolderAccess.makeBookmark(for: url) else {
            // makeBookmark throwing means security-scoped bookmarking failed (the app isn't signed
            // with an effective bookmarks.app-scope entitlement on this machine). Not a user
            // cancel, so tell the user instead of leaving a dead button + a stuck notice.
            Self.grantLog.error("grant: folder \(folderID, privacy: .public) makeBookmark FAILED")
            presentFolderGrantFailed(folderName: url.lastPathComponent)
            return
        }
        var updated = settings
        // Re-find the index after the async picker; settings may have changed while it was open.
        guard let idx = updated.watchedFolders.firstIndex(where: { $0.id == folderID }) else {
            Self.grantLog.info("grant: folder \(folderID, privacy: .public) index gone after picker; resolving notice")
            noticeCenter?.resolve(notice)
            return
        }
        updated.watchedFolders[idx].bookmarkData = bookmark
        updated.watchedFolders[idx].displayName = url.lastPathComponent
        update(settings: updated)
        // Verified grant: the bookmark resolves AND the directory lists (the same capability test
        // the watcher uses, so they can't disagree and re-post what we just cleared). On success
        // clear the notice now rather than waiting on the watcher's async reconcile. On failure
        // the access genuinely didn't take, so keep the notice and surface why -- otherwise the
        // button looks broken (it's the user's recurring complaint).
        let granted = FolderAccess.isAccessible(bookmark: bookmark)
        Self.grantLog.info("grant: folder \(folderID, privacy: .public) verified granted=\(granted, privacy: .public)")
        if granted {
            noticeCenter?.noteAction(.grantFolderAccess, on: notice)
            noticeCenter?.resolve(notice)
        } else {
            presentFolderGrantFailed(folderName: url.lastPathComponent)
        }
    }

    /// A folder grant the user actively made didn't take: macOS handed back a folder CopyNest
    /// still can't read (most often because this build isn't code-signed with effective
    /// folder-access entitlements). Shown only after a real pick (never on cancel), so
    /// "Grant Access…" never reads as a silent no-op. The access-lost notice stays up on purpose:
    /// access really did fail, and the user can retry or turn folder watching off from it.
    private func presentFolderGrantFailed(folderName: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "CopyNest still can’t read “\(folderName)”."
        alert.informativeText = """
            macOS didn’t grant access to that folder, so screenshot capture from it can’t resume. \
            Try choosing it again, or turn off folder watching. If this keeps happening, the app \
            may not be signed with folder-access permissions on this Mac.
            """
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }

    /// "Stop watching": drop the folder from settings (restarts the watcher without it) and
    /// resolve the notice for good. Unlike the grant path, resolving here is unconditional: a
    /// removed folder can't become readable on its own, so we clear it on this runloop tick for
    /// immediate feedback. The watcher's reconcile-drop sweep also resolves the same id moments
    /// later (a harmless idempotent no-op), kept so removal via Settings is covered too.
    private func stopWatchingFolderFromNotice(_ notice: UserNotice) {
        guard let folderID = folderID(from: notice) else { return }
        var updated = settings
        updated.watchedFolders.removeAll { $0.id == folderID }
        update(settings: updated)
        noticeCenter?.noteAction(.stopWatchingFolder, on: notice)
        noticeCenter?.resolve(notice)
    }

    /// One-tap Paste of the last clip from the popover. It must drive the SHARED panel VM's
    /// gated `pasteRow` (not AppDelegate.paste directly): `deliverGated` lives on the VM and
    /// AppDelegate.paste is its DOWNSTREAM onPaste target, so a direct call would skip the
    /// Touch ID gate. So a credential demands Touch ID and re-places ConcealedType, a row
    /// revealed this session pastes without a second prompt, a nil gate fails closed. The VM is
    /// built + reloaded first (without showing the panel) so `deliverGated`'s secret-shape
    /// check sees the row even on a fresh launch, reusing the one VM (decision 3).
    ///
    /// fix-10 (Decision 2): when the SAME `PopoverLockPolicy` that gates the feed holds, this
    /// does NOT build-and-use the VM at all -- it opens the real panel (which applies the auth
    /// gate: `opensLocked`, `setLocked`, the auto `requestUnlock`) and returns. No paste-after-
    /// auth continuation: an auto-paste firing after an auth sheet is a surprise delivery into a
    /// possibly-changed frontmost app, so the user picks the row in the panel once it unlocks.
    private func pasteClip(id: UUID) {
        guard !popoverIsLocked else { openPanel(); return }
        buildPanelIfNeeded()                     // sets self.panelVM if it wasn't built yet (only when the query is ready)
        guard let vm = panelVM else { return }
        // A locked VM no-ops every action (including paste); don't quietly bypass it. Belt and
        // braces alongside the policy check above (buildPanelIfNeeded also seeds fresh VMs locked).
        guard !vm.isLocked else { return }
        Task {
            await vm.reload()   // refresh allRows so deliverGated re-classifies the row before paste
            // Paste through the SAME gated funnel a panel row uses: reload first so a credential
            // captured (or expired) in the gap is re-classified, then pasteRow re-gates by id. A row
            // that vanished between the popover render and the click simply no-ops (no decrypt).
            vm.pasteRow(id: id, asPlainText: false)
        }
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
        guard let panel = buildPanelIfNeeded(), let vm = panelVM else { return }
        // Re-derive the mode from settings on every open-from-hidden, then size the
        // window to it BEFORE show so a quick-strip user sees the strip each fresh open
        // (the panel is built once and retained, so this re-show branch must re-pick).
        // Re-check Accessibility each open: a dev rebuild can revoke it (TCC identity
        // churn), so the one-key-paste hint must reflect the current grant, not the
        // value captured when the panel was first built.
        vm.showsAccessibilityHint = !AccessibilityPermission.isGranted
        vm.setLocked(opensLocked)             // locked-implies-wiped: drops last session's plaintext
        vm.requestOpen()
        sizeWindowToMode()
        panel.show()
        attemptStartRecordingDetector()           // ui-15: start the mask detector on show, gated by preflight
        vm.onAppear()
        if opensLocked { vm.requestUnlock() }     // auto-prompt; Unlock button = retry
    }

    /// Try to bring up the recording-mask detector for the visible panel. start() preflights with no
    /// prompt: granted -> it runs (and we resolve any pending notice + log the first transition);
    /// ungranted with the mask wanted -> we post screenRecordingNeeded once (deduped by inbox id). The
    /// panel is excluded from capture by .none either way; this only drives the extra in-content mask.
    private func attemptStartRecordingDetector() {
        guard let recordingDetector else { return }
        if recordingDetector.start() {
            resolvePermissionNotice(.screenRecordingNeeded, log: "Screen recording granted, detector started")
            return
        }
        guard settings.maskWhileRecording else { return }
        if noticeCenter?.contains(kind: .screenRecordingNeeded) != true {
            noticeCenter?.post(.screenRecordingNeeded())
        }
    }

    /// Resolve a pending permission notice (if live) and log the grant, once. The `contains` guard is
    /// what keeps the log line from firing on every panel open; `resolvePermission` is already an
    /// idempotent no-op for an absent id. Shared by the clipboard (capture-tick) and screen-recording
    /// (panel-open) resolve paths.
    private func resolvePermissionNotice(_ kind: NoticeKind, log: String) {
        guard let center = noticeCenter, center.contains(kind: kind) else { return }
        center.resolvePermission(id: kind.rawValue)
        appLog?.info("permissions", log)
    }

    /// Build the panel window + VM once and retain them, returning the window. Idempotent:
    /// a second call returns the existing window without rebuilding (so `openPanel` and the
    /// popover's gated paste share the ONE VM, the single source of truth for paste/reveal
    /// state). Construction only; showing and the per-open mode/lock re-derivation stay in
    /// `openPanel`. nil only if the query isn't ready yet (pre-bootstrap).
    @discardableResult
    private func buildPanelIfNeeded() -> PanelWindow? {
        if let panel { return panel }
        guard let query = historyQuery else { return nil }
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
            onMoveToSecure: { [weak self] id in self?.moveToSecure(rowID: id) },
            availableTransforms: transformConfig.availableTransforms(),
            onUnlock: { [weak self] in
                self?.mustAuthenticateOnOpen = false
                self?.rebuildSearchIndexIfNeeded()
                // Re-feed the popover model. This clears the lock badge only when
                // requireTouchIDOnOpen is off; when it's on, popoverIsLocked stays true by the
                // unified predicate, so the badge deliberately stays lit through this session
                // (Decision 1).
                self?.refreshMenuBarCount()
                // The gate is deviceOwnerAuthentication (Touch ID or password); LAContext doesn't
                // reliably report which, so the line stays honest at "Unlocked".
                self?.appLog?.info("security", "Unlocked")
            },
            onIdleLock: { [weak self] in self?.lockNow(forceReauthOnNextOpen: false, reason: .idle) },
            appLog: appLog
        )
        // showsAccessibilityHint / requestOpen() are per-open state; openPanel sets them
        // before every show. The builder only constructs, so a build-via-paste (the popover's
        // gated path) doesn't touch hint/mode on a panel it never shows.
        self.panelVM = vm
        // fix-11 Fable re-review MINOR: seed the fresh VM as never-opened. pasteClip can reach
        // this builder and call reload() for a popover one-tap paste WITHOUT ever showing the
        // panel; openPanel's own requestOpen()/onAppear() (called right after, on every real
        // show) clear this immediately, so a legitimate open is unaffected.
        vm.markNeverOpened()
        // fix-10 (Decision 2, belt and braces): seed the fresh VM locked whenever either auth
        // setting is on, so NO caller can ever meet a born-unlocked VM. pasteClip's own policy
        // check already routes to openPanel() before reaching this builder, but this closes the
        // hole structurally rather than relying on every future caller remembering the check.
        // A wipe on an empty, never-loaded VM is harmless; openPanel's own setLocked (per-open)
        // still applies on every real show.
        vm.setLocked(settings.requireTouchIDOnOpen || mustAuthenticateOnOpen)
        // ui-18: seed the banners with the current Listed slice and route each banner's actions +
        // body-tap through the same per-notice handlers the menu-bar surfaces use. The noticeObserver
        // keeps `listedNotices` live after.
        vm.listedNotices = noticeCenter?.listed ?? []
        vm.onNoticeAction = { [weak self] action, notice in self?.handleNoticeAction(action, on: notice) }
        // The panel surfaces the notice card itself (NoticeBanner's own .popover), so a banner tap
        // only LOGS the open here. It must NOT call handleNoticeOpen, which opens the menu-bar popover
        // anchored at the status item -- away from the panel, and it would dismiss the floating panel.
        // The menu-bar icon + right-click fallback keep handleNoticeOpen (menuBar?.onNoticeOpen).
        vm.onNoticeOpen = { [weak self] notice in self?.noticeCenter?.noteOpened(notice) }
        let window = PanelWindow(rootView: HistoryPanelView(viewModel: vm))
        self.panel = window
        // fix-09 #3: while a reveal/paste/unlock auth sheet is up, the panel must not read its
        // resignKey (the sheet took NSApp.keyWindow) as a click-away and close out from under it.
        window.suppressAutoHide = { [weak vm] in vm?.isAuthenticating ?? false }
        // Every hide path funnels through PanelWindow.hide() (including the resignKey
        // click-away the app never sees), so this one hook cancels the VM's pending
        // expiry reload on every dismiss.
        window.onHide = { [weak self] in
            self?.panelVM?.panelDidHide()
            self?.recordingDetector?.stop()   // ui-15: the mask is only needed while the panel is visible
        }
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
        // Seed the log-state to the current value before subscribing so the initial replay matches
        // and we log only real flips (feature-16), not a spurious "cleared" on panel build.
        lastLoggedRecordingState = recordingDetector?.isRecording ?? false
        recordingMaskObserver = recordingDetector?.$isRecording
            .removeDuplicates()
            .sink { [weak self] isRecording in
                guard let self else { return }
                self.panelVM?.isMaskedForRecording = isRecording
                if self.lastLoggedRecordingState != isRecording {
                    self.lastLoggedRecordingState = isRecording
                    self.appLog?.info("security", isRecording ? "Recording mask engaged" : "Recording mask cleared")
                }
            }
        return window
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
            // feature-16: the clipboard was written for every result except .notPermitted (where we
            // failed and prompt). A credential line carries no byte size; built from the target app
            // + shape only, never request.plainText.
            if result != .notPermitted {
                let targetApp = pasteCoordinator.targetAppDisplayName ?? "an app"
                self.appLog?.info("paste", LogMessage.paste(request: toWrite, targetApp: targetApp))
            }
            if result == .notPermitted {
                self.promptForAccessibilityOnce()
            } else if self.panel?.isVisible == true {
                // Still visible only on the no-keystroke paths (.disabled, .eventCreationFailed):
                // a .posted paste was already hidden by onBeforeKeystroke, and hiding again would
                // re-run panelDidHide's bookkeeping (idle-lock re-arm) for nothing.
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
            // feature-16: copy-without-paste (ui-07). Same concealed/no-size discipline as paste.
            self?.appLog?.info("paste", LogMessage.copyToClipboard(request: request))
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

    /// Escalate a row to the Secrets category in place (feature-14). fix-09: no TTL recompute --
    /// the record keeps its original expiry (or none), pinned or not; manually securing a clip is
    /// not a fresh credential capture. On a real change: drop the now-secret row from the
    /// in-memory search index (its plaintext must not stay searchable this session), log one
    /// metadata-only security line (no content, no row id), and refresh the open panel so the row
    /// re-fetches masked, keeping its position. Metadata only; no decrypt.
    private func moveToSecure(rowID: UUID) {
        guard let store else { return }
        let style = settings.secretMaskStyle   // feature-17 R3.3: the live style at escalation time
        Task { [weak self] in
            let changed = (try? await store.reclassifyAsCredential(id: rowID, style: style)) ?? false
            guard changed else { return }
            await self?.searchIndex?.remove(ids: [rowID])
            self?.appLog?.info("security", "Reclassified a clip to Secret")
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
                // feature-16: log the expiry count (metadata only) and trim the activity log on the
                // same panel-open cadence the clip purge rides.
                if !purged.isEmpty { self?.appLog?.info("maintenance", "Purged \(purged.count) expired clips (TTL)") }
                await self?.logStore?.purge(now: Date())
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

    /// A refresh is running; another commit arrived while it ran, so loop once more.
    private var captureRefreshInFlight = false
    private var captureRefreshPending = false

    /// A capture was committed (fresh insert or dedup-bump), from any path. Pulse the menu-bar
    /// icon (per commit, unless muted), then refresh the open panel + header count. The single
    /// capture→UI hook. The panel/count refresh is trailing-coalesced: a burst (folder-watch
    /// drop, rapid re-copy) collapses to one in-flight refresh plus one final pass, so N commits
    /// don't trigger N store reads, while the last commit still sees final state.
    @MainActor
    private func handleCaptureCommitted(category: PrimaryType) async {
        // ui-14: pulse only when the master animation is on AND this category is animated. The
        // category is consumed HERE and never passed to pulseCapture()/MenuBarController, so the
        // pulse can't vary by category (a per-category visual would signal "a secret was copied").
        if settings.shouldAnimateCapture(for: category) { menuBar?.pulseCapture() }
        // feature-16: trim the activity log on the capture cadence (the other neighbour of the
        // ClipStore purge), so the ring-buffer rides the same high-frequency hook.
        if let logStore { Task { await logStore.purge(now: Date()) } }
        guard !captureRefreshInFlight else { captureRefreshPending = true; return }
        captureRefreshInFlight = true
        defer { captureRefreshInFlight = false }
        repeat {
            captureRefreshPending = false
            await refreshPanelIfNeeded()
            refreshMenuBarCount()
        } while captureRefreshPending
    }

    /// Starts the pasteboard poll loop once, at `bootstrap()`. `self` is captured weakly so the
    /// running loop never keeps the delegate alive. fix-15: the loop is started exactly once and
    /// never stopped/restarted for pause/resume anymore -- `togglePause()` calls `poller.setPaused`
    /// instead, so this function has no resume caller to stay in sync with.
    private func startPolling(_ poller: PasteboardPoller, coordinator: CaptureCoordinator) {
        Task {
            await poller.start { snapshot in
                let frontmost = await MainActor.run { NSWorkspace.shared.frontmostApplication }
                await coordinator.handle(
                    snapshot: snapshot,
                    sourceBundleID: frontmost?.bundleIdentifier,
                    sourceAppName: frontmost?.localizedName
                )
                // No panel/count refresh here: the coordinator's onCapture hook
                // (handleCaptureCommitted) drives that for EVERY capture path (poll, image,
                // folder-watch, dedup-bump), so a skip no longer triggers a needless reload.
            }
        }
    }

    /// True after a panic / Lock Now until the next successful unlock: the next panel
    /// open must authenticate even when requireTouchIDOnOpen is off ("I locked it;
    /// unlocking takes me"). Also covers a panic fired before the VM ever existed.
    private var mustAuthenticateOnOpen = false

    /// Why a lock fired, so feature-16 can log the trigger. `lockNow` does NOT clear history (it
    /// hides + wipes the in-memory index + forces re-auth); a true history-clear line is forward-
    /// declared for when Clear History wires `ClipStore.deleteAll`.
    private enum LockReason { case panic, menu, idle }

    /// Panic (⌃⌥⌘L), the menu's Lock Now (both forceReauthOnNextOpen: true), and the
    /// idle timer (false: wipe always, re-auth only if requireTouchIDOnOpen). Order:
    /// flag, snap-hide (onHide clears revealed + schedules), VM wipe, index wipe.
    /// ocrTask is deliberately not cancelled: a late index add no-ops against the
    /// wiped index, and the encrypted attach is wanted (see the plan's decision 7).
    private func lockNow(forceReauthOnNextOpen: Bool = true, reason: LockReason = .menu) {
        if forceReauthOnNextOpen { mustAuthenticateOnOpen = true }
        panel?.hide()
        panelVM?.setLocked(true)
        // §6.4 in-memory hygiene: the search index dies with the lock. The post-unlock
        // rebuild now runs only behind the auth gate (openPanel / onUnlock).
        Task { await searchIndex?.wipe() }
        switch reason {
        case .panic: appLog?.warning("security", "Locked (panic ⌃⌥⌘L)")
        case .menu: appLog?.info("security", "Locked (Lock Now)")
        case .idle: appLog?.info("security", "Locked (idle \(settings.idleLockSeconds / 60)m)")
        }
        // Re-feed so the menu-bar icon gains the lock badge promptly (the model reads isLocked).
        refreshMenuBarCount()
    }

    /// fix-15: a single idempotent `setPaused` call on each actor, not the old stop-then-start
    /// Task pair. That pair raced: pause spawned a Task to call `poller.stop()`, resume spawned a
    /// separate Task to call `startPolling` -> `poller.start()`; if the resume Task won the actor
    /// and ran first, `start()` saw a live task and no-op'd, then the still-pending pause Task's
    /// `stop()` landed after and killed the loop for good -- pause could not be resumed. One Task
    /// awaiting both `setPaused` calls in order has no such ordering to lose, and covers folder
    /// watch too (previously pause never touched `screenshotWatcher` at all).
    private func togglePause() {
        paused.toggle()
        Task { [weak self] in
            guard let self else { return }
            // Read `paused` here, not a value captured before this Task was scheduled: a rapid
            // second toggle can enqueue another Task first, so only a live read inside the body
            // guarantees whichever Task runs last applies the latest UI state, not a stale snapshot.
            let isPaused = self.paused
            await self.poller?.setPaused(isPaused)
            await self.screenshotWatcher?.setPaused(isPaused)
        }
        // Refresh with the REAL count (and the live last clip) so pausing no longer zeroes
        // the header; the quick row's Pause/Resume label flips from the fed `paused`.
        refreshMenuBarCount()
    }

    /// Bug G: the popover switch is a MASTER for all screenshot/image capture, not just the folder
    /// path. Turning it OFF stops capture entirely (clipboard images AND folder-watch). Turning it ON
    /// re-enables only the permissionless clipboard image path; folder-watch stays user-controlled in
    /// Settings ▸ Capture (it needs an explicit folder grant, so we never silently switch it on here).
    /// Routes through the same update(settings:) path, so it persists, re-feeds the coordinator +
    /// watcher, and is logged by the settings observer (one metadata line per changed field, so an
    /// any-on -> off flip that clears both gates emits two lines). The master decision is the pure,
    /// unit-tested `AppSettings.togglingScreenshotMaster()`.
    private func toggleScreenshotCapture() {
        update(settings: settings.togglingScreenshotMaster())
        // The popover stays open on this toggle (unlike the other commands), so re-feed the menu-bar
        // model: it rebuilds the open popover's content with the new master state, so the switch
        // reflects the flip in place instead of only on the next open.
        refreshMenuBarCount()
    }

    /// ui-19: build the Settings ▸ Logs view model over the app's real LogStore + the live notice
    /// center. Returns nil before bootstrap (the store isn't up); Settings only opens after bootstrap,
    /// so it is non-nil in practice. `live` and `onNoticeAction` reuse the exact pieces the panel and
    /// menu-bar notice surfaces already use, so a still-live notice stays actionable from the Logs.
    func makeLogsViewModel() -> LogsViewModel? {
        guard let logStore else { return nil }
        return LogsViewModel(
            store: logStore,
            live: { [weak self] in self?.noticeCenter?.inbox ?? [] },
            onNoticeAction: { [weak self] action, notice in self?.handleNoticeAction(action, on: notice) },
            policy: .current
        )
    }

    /// ui-13: build the Settings ▸ Permissions view model over the app's real permission probes. The
    /// probes are READ-ONLY reflections of OS / login-item / folder state; the VM never grants or
    /// persists anything. The clipboard read uses the VM's 15.4-gated default. `log` routes the two
    /// metadata-only permission lines into the same activity log every other app-action uses. nil
    /// before bootstrap, like makeLogsViewModel.
    func makePermissionsViewModel() -> PermissionsViewModel? {
        guard let appLog else { return nil }
        return PermissionsViewModel(
            accessibilityGranted: { AccessibilityPermission.isGranted },
            loginItemEnabled: { [weak self] in self?.loginItems.isEnabled ?? false },
            folderStatuses: { [weak self] in self?.watchedFolderHealth() ?? [] },
            settingsSnapshot: { [weak self] in self?.settings ?? .default },
            log: appLog
        )
    }

    /// Map each watched folder to whether it is usable right now, for the Permissions folder-health
    /// summary. A bookmarked folder uses the same `isAccessible` capability test the watcher uses (so
    /// they can't disagree); a seeded default with no bookmark (Desktop, resolved directly when
    /// unsandboxed) is treated as accessible. Metadata only (a display name + a bool), never content.
    private func watchedFolderHealth() -> [WatchedFolderHealth] {
        settings.watchedFolders.map { folder in
            let accessible = folder.bookmarkData.map(FolderAccess.isAccessible(bookmark:)) ?? folder.isDefault
            return WatchedFolderHealth(displayName: folder.displayName, isAccessible: accessible)
        }
    }

    private var settingsWindow: NSWindow?

    /// Restore `.accessory` only when this is the LAST policy-window leaving the screen.
    /// Four retained windows (Settings, What's New, About, Acknowledgements) flip the app to
    /// `.regular` while up; each keeps its OWN willClose observer (so closing one can't unhook
    /// another, the ui-10 fix). But the *action* on close must be shared: with two of them open,
    /// dropping to `.accessory` the moment the first closes would kill the Dock icon and the
    /// surviving window's foreground emphasis. So restore only when no OTHER policy-window is
    /// still visible.
    ///
    /// Subtlety: willCloseNotification fires while `closing` is STILL isVisible (it hides AFTER
    /// the notification), so we must exclude it from the check; otherwise the just-closed window
    /// always looks visible and the app would never drop to `.accessory` even when the last
    /// window closes. Each handler passes its own window; we test only the OTHER three.
    private func restoreAccessoryUnlessOtherPolicyWindowVisible(closing: NSWindow?) {
        let others = [settingsWindow, whatsNewWindow, aboutWindow, acknowledgementsWindow]
            .compactMap { $0 }
            .filter { $0 !== closing }
        guard !others.contains(where: \.isVisible) else { return }
        NSApp.setActivationPolicy(.accessory)
    }

    /// ui-13: open Settings landing directly on `section`. Writes the SAME @AppStorage key the sidebar
    /// reads (via the shared `SettingsSection.selectionDefaultsKey` constant) BEFORE building/showing
    /// the window, so the deep-link target is selected when the view first appears. The seam a future
    /// ui-12/ui-15 permission notice calls as `openSettings(to: .permissions)`.
    func openSettings(to section: SettingsSection) {
        UserDefaults.standard.set(section.rawValue, forKey: SettingsSection.selectionDefaultsKey)
        openSettings()
    }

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

        let hosting = NSHostingController(rootView: SettingsRoot(delegate: self))
        // Drive the window's resize bounds from SettingsView's .frame(minWidth…maxWidth) instead of
        // the NavigationSplitView's unreliable fitting size. Without this the window opened too small,
        // so the content overflowed it: the sidebar was pushed off the left edge and the detail pane
        // clipped on the right (most visible on the wide Logs tab).
        hosting.sizingOptions = [.minSize, .maxSize]
        let window = NSWindow(contentViewController: hosting)
        window.title = "CopyNest Settings"
        // .resizable so the min/ideal/max frame is actually usable; open at the ideal within bounds.
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.setContentSize(NSSize(width: SettingsLayout.windowIdealWidth, height: SettingsLayout.windowIdealHeight))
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

    /// Drops back to .accessory once the Settings window closes, but only if no OTHER
    /// policy-window is still up (the shared guard keeps the Dock icon while another stays open).
    /// The window is reused, not recreated, so this observer is registered once and never removed.
    private func restoreAccessoryPolicyWhenSettingsCloses(_ window: NSWindow) {
        settingsCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] notification in
            // Read the closing window off the task-isolated notification BEFORE hopping onto the
            // main actor: the cast is nonisolated, and capturing `notification` itself into the
            // assumeIsolated block trips Swift 6's sending-risks-data-race check.
            let closing = notification.object as? NSWindow
            MainActor.assumeIsolated {
                self?.restoreAccessoryUnlessOtherPolicyWindowVisible(closing: closing)
            }
        }
    }

    /// Present the custom About window (ux #14), replacing orderFrontStandardAboutPanel. Reuses the
    /// showWhatsNew window pattern exactly: build once, retain in `aboutWindow`, flip to .regular
    /// while up so an .accessory app's window can become key, back to .accessory on its OWN close via
    /// `aboutCloseObserver` (NOT the Settings or What's New observer -- sharing one would clobber the
    /// other's Dock-icon restore, the ui-10 bug). Shows no clipboard content, so no ScreenCapturePolicy
    /// exclusion (the same call ui-10 made for What's New).
    private func showAbout() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let aboutWindow {
            aboutWindow.makeKeyAndOrderFront(nil)
            return
        }
        let version = AboutCopy.versionLine(
            short: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String,
            build: Bundle.main.infoDictionary?["CFBundleVersion"] as? String
        )
        let view = AboutView(
            versionLine: version,
            onWebsite: { NSWorkspace.shared.open(AboutLinks.website) },
            onSource: { NSWorkspace.shared.open(AboutLinks.sourceRepo) },
            onLicense: { [weak self] in self?.showAcknowledgements(focus: .copyNestGPL) },
            onWhatsNew: { [weak self] in self?.showWhatsNew() },
            onAcknowledgements: { [weak self] in self?.showAcknowledgements(focus: nil) }
        )
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "About CopyNest"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.aboutWindow = window
        restoreAccessoryPolicyWhenAboutCloses(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// Drops back to .accessory once the About window closes (only when no OTHER policy-window
    /// is still up). Stores its OWN observer so the windows can't unhook each other (ui-10), and
    /// shares the guard so an open sibling keeps the Dock icon.
    private func restoreAccessoryPolicyWhenAboutCloses(_ window: NSWindow) {
        aboutCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] notification in
            // Read the closing window off the task-isolated notification BEFORE hopping onto the
            // main actor: the cast is nonisolated, and capturing `notification` itself into the
            // assumeIsolated block trips Swift 6's sending-risks-data-race check.
            let closing = notification.object as? NSWindow
            MainActor.assumeIsolated {
                self?.restoreAccessoryUnlessOtherPolicyWindowVisible(closing: closing)
            }
        }
    }

    /// Present the Acknowledgements window (the bundled-license reader). `focus` pre-selects an
    /// entry: the About "License" button passes `.copyNestGPL` so it opens on the app's own GPL;
    /// the "Acknowledgements" button passes nil (starts on the first entry). Same window pattern as
    /// About/What's New, own retained window + observer. No clipboard content.
    private func showAcknowledgements(focus: Acknowledgement?) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let acknowledgementsWindow {
            acknowledgementsWindow.makeKeyAndOrderFront(nil)
            return
        }
        let view = AcknowledgementsView(focus: focus)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "Acknowledgements"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.acknowledgementsWindow = window
        restoreAccessoryPolicyWhenAcknowledgementsCloses(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// Drops back to .accessory once the Acknowledgements window closes (only when no OTHER
    /// policy-window is still up). Stores its OWN observer so the windows can't unhook each
    /// other's restore (the ui-10 Dock-icon bug), and shares the guard so an open sibling
    /// (e.g. the About window that spawned this one) keeps the Dock icon.
    private func restoreAccessoryPolicyWhenAcknowledgementsCloses(_ window: NSWindow) {
        acknowledgementsCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] notification in
            // Read the closing window off the task-isolated notification BEFORE hopping onto the
            // main actor: the cast is nonisolated, and capturing `notification` itself into the
            // assumeIsolated block trips Swift 6's sending-risks-data-race check.
            let closing = notification.object as? NSWindow
            MainActor.assumeIsolated {
                self?.restoreAccessoryUnlessOtherPolicyWindowVisible(closing: closing)
            }
        }
    }

    // MARK: - Update notes (ui-10)

    /// The current marketing version from the bundle ("0.1.0"). A missing key (never in a real
    /// build) reads as "0.0.0", which the decision treats as not-an-advance, so nothing pops.
    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0.0.0"
    }

    /// The pure update-notes decision for the CURRENT state (version, marker, flag, whether the
    /// version has notes). One place builds the four inputs so the launch check and the badge
    /// query can't drift apart.
    private var currentUpdateOutcome: UpdateNotesDecision.Outcome {
        UpdateNotesDecision.evaluate(
            currentVersion: currentVersion,
            lastSeenVersion: updateNotesStore.lastSeenVersion,
            showUpdateNotesOnLaunch: settings.showUpdateNotesOnLaunch,
            hasNotesForCurrent: releaseNotes.notes.entry(for: currentVersion) != nil
        )
    }

    /// Whether there are notes the user hasn't seen (drives the menu-bar sparkle + What's New
    /// row). A badge-only query the menu feed can call any time; it never auto-shows.
    private var hasUnseenUpdateNotes: Bool { currentUpdateOutcome.badge }

    /// On launch: decide whether to pop the notes, badge, or silently advance the marker. Runs
    /// after the store/menu are up; does not block launch (the notes file is small and bundled).
    private func runUpdateNotesCheckAtLaunch() {
        let outcome = currentUpdateOutcome
        if outcome.storeSilently {
            updateNotesStore.lastSeenVersion = currentVersion   // fresh install / no-notes advance
        }
        if outcome.autoShow {
            showWhatsNew()                                       // writes lastSeenVersion on show
        }
        // The badge needs no extra call beyond this re-feed: refreshMenuBarCount reads
        // hasUnseenUpdateNotes, so the sparkle lights immediately even before the first capture.
        refreshMenuBarCount()
    }

    /// The willClose observer for the (reused) What's New window. Kept SEPARATE from the
    /// Settings observer: both windows flip the policy to .regular while up and restore
    /// .accessory on close, and sharing one observer would let closing one window clobber the
    /// other's restore (a lingering Dock icon). Registered once; never removed (the window
    /// lives for the app's lifetime, isReleasedWhenClosed = false).
    private var whatsNewCloseObserver: NSObjectProtocol?

    /// Present the What's New window (the auto-popup and the menu's What's New both call this).
    /// Writes lastSeenVersion = current ON SHOW (the user has been given the notes), then
    /// re-feeds the menu bar so the sparkle + the What's New row clear immediately. Shows no
    /// clipboard content, so no ScreenCapturePolicy exclusion (decision 7). Reuses the
    /// openSettings window pattern: build once, retain, flip to .regular while up so an
    /// .accessory app's window can become key, back to .accessory on its own close.
    private func showWhatsNew() {
        let version = currentVersion
        guard let entry = releaseNotes.notes.entry(for: version) else { return }  // nothing to show

        // The viewed transition: mark seen on show, then clear the badge.
        updateNotesStore.lastSeenVersion = version
        refreshMenuBarCount()

        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        if let whatsNewWindow {
            whatsNewWindow.makeKeyAndOrderFront(nil)
            return
        }
        // One inversion point per surface: the checkbox is opt-OUT, so it binds to the inverse
        // of showUpdateNotesOnLaunch and routes the write back through update(settings:).
        let suppressBinding = Binding(
            get: { [weak self] in !(self?.settings.showUpdateNotesOnLaunch ?? true) },
            set: { [weak self] suppress in
                guard let self else { return }
                var s = self.settings
                s.showUpdateNotesOnLaunch = !suppress
                self.update(settings: s)
            }
        )
        let view = WhatsNewView(version: version, entry: entry, suppressAutoPopup: suppressBinding) {
            [weak self] in self?.whatsNewWindow?.close()
        }
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.title = "What's New in CopyNest"
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.center()
        self.whatsNewWindow = window
        restoreAccessoryPolicyWhenWhatsNewCloses(window)
        window.makeKeyAndOrderFront(nil)
    }

    /// Drops back to .accessory once the What's New window closes (only when no OTHER
    /// policy-window is still up). Stores its own observer so the windows don't unhook each
    /// other (ui-10), and shares the guard so an open sibling keeps the Dock icon.
    private func restoreAccessoryPolicyWhenWhatsNewCloses(_ window: NSWindow) {
        whatsNewCloseObserver = NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { [weak self] notification in
            // Read the closing window off the task-isolated notification BEFORE hopping onto the
            // main actor: the cast is nonisolated, and capturing `notification` itself into the
            // assumeIsolated block trips Swift 6's sending-risks-data-race check.
            let closing = notification.object as? NSWindow
            MainActor.assumeIsolated {
                self?.restoreAccessoryUnlessOtherPolicyWindowVisible(closing: closing)
            }
        }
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
