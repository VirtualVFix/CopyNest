// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import XCTest
@testable import CopyNestCore
@testable import CopyNestUI

/// ui-13 (Settings ▸ Permissions). The headless contract: `PermissionsViewModel` re-reads the live
/// permission probes (all injected as fakes here, no live OS), builds four grouped row sets, owns the
/// deep-link URLs + the one-time Accessibility request, and emits two metadata-only `AppLog` lines
/// (a deep-link open, a detected grant/revoke). The render, the system prompt, and a live grant are
/// the user's live pass; this pins every pure decision. Metadata only: no test surfaces clipboard
/// content, because none ever reaches a row.
@MainActor
final class PermissionsViewModelTests: XCTestCase {

    /// Thread-safe recording spy for the `@Sendable` `AppLogging` seam, so the logging tests can
    /// assert the SHAPE of a permissions line and prove no clipboard content leaked.
    final class PermissionsLogSpy: AppLogging, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [LogEntry] = []
        func log(_ level: LogLevel, category: String, _ message: String) {
            lock.lock(); defer { lock.unlock() }
            storage.append(LogEntry(timestamp: Date(), level: level, category: category, source: .app, message: message))
        }
        var entries: [LogEntry] {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
        var messages: [String] { entries.map(\.message) }
    }

    private func makeVM(
        accessibility: @escaping () -> Bool = { false },
        clipboard: @escaping () -> PasteboardAccess = { .unknown },
        loginItem: @escaping () -> Bool = { false },
        folders: @escaping () -> [WatchedFolderHealth] = { [] },
        settings: @escaping () -> AppSettings = { .default },
        requestPrompt: @escaping () -> Bool = { false },
        openURL: @escaping (URL) -> Void = { _ in },
        log: AppLogging = NoopAppLog()
    ) -> PermissionsViewModel {
        PermissionsViewModel(
            accessibilityGranted: accessibility,
            clipboardAccess: clipboard,
            loginItemEnabled: loginItem,
            folderStatuses: folders,
            settingsSnapshot: settings,
            requestAccessibilityPrompt: requestPrompt,
            openURL: openURL,
            log: log
        )
    }

    private func section(_ vm: PermissionsViewModel, _ group: PermissionGroup) -> PermissionGroupSection? {
        vm.sections.first { $0.group == group }
    }

    private func row(_ vm: PermissionsViewModel, _ id: PermissionRowID) -> PermissionRow? {
        vm.sections.flatMap(\.rows).first { $0.id == id }
    }

    // MARK: - 1-4. The four grouped row sets

    func testAppManagedGroupRows() {
        let vm = makeVM()
        vm.onAppear()
        XCTAssertEqual(
            section(vm, .appManaged)?.rows.map(\.id),
            [.launchAtLogin, .autoPaste, .captureImages, .watchFolders, .touchIDReveal, .ignoredApps]
        )
    }

    func testSystemManagedGroupRows() {
        let vm = makeVM()
        vm.onAppear()
        XCTAssertEqual(section(vm, .systemManaged)?.rows.map(\.id), [.accessibility, .clipboard])
    }

    func testAlwaysOnGroupRows() {
        let vm = makeVM()
        vm.onAppear()
        let rows = section(vm, .alwaysOn)?.rows ?? []
        XCTAssertEqual(rows.map(\.id), [.sandbox, .encryption, .screenCaptureProtection, .recordingMask])
        XCTAssertTrue(rows.allSatisfy { $0.status == .info }, "always-on rows are informational")
        XCTAssertTrue(rows.allSatisfy { $0.control == .readOnly }, "always-on rows have no control")
    }

    func testNotInUseGroupRow() {
        let vm = makeVM()
        vm.onAppear()
        let rows = section(vm, .notInUse)?.rows ?? []
        XCTAssertEqual(rows.map(\.id), [.iCloudSync])
        XCTAssertEqual(rows.first?.status, .info)
        XCTAssertEqual(rows.first?.control, .readOnly)
    }

    // MARK: - 5-6. System-managed status maps (security: OS truth, never optimism)

    func testAccessibilityStatusFromProbe() {
        let granted = makeVM(accessibility: { true })
        granted.onAppear()
        XCTAssertEqual(row(granted, .accessibility)?.status, .on)
        XCTAssertEqual(row(granted, .accessibility)?.control, .requestAndSystemSettings)

        let denied = makeVM(accessibility: { false })
        denied.onAppear()
        XCTAssertEqual(row(denied, .accessibility)?.status, .attention)
    }

    func testClipboardStatusMapsEachPasteboardAccess() {
        for (access, expected) in [(PasteboardAccess.allow, PermissionStatus.on),
                                   (.ask, .ask),
                                   (.deny, .attention),
                                   (.systemDefault, .ask),
                                   (.unknown, .unavailable)] {
            let vm = makeVM(clipboard: { access })
            vm.onAppear()
            XCTAssertEqual(row(vm, .clipboard)?.status, expected, "\(access) should map to \(expected)")
        }
        // The pre-15.4 / unavailable case is rendered honestly as "Managed by macOS 15.4+", NEVER as
        // a denial: a wrong "denied" misleads the user about their own clipboard.
        let unavailable = makeVM(clipboard: { .unknown })
        unavailable.onAppear()
        let detail = row(unavailable, .clipboard)?.detail ?? ""
        XCTAssertTrue(detail.contains("Managed by macOS 15.4+"), "unknown reads as managed-by-OS")
        XCTAssertFalse(detail.localizedCaseInsensitiveContains("denied"), "never label the unknown state denied")
    }

    // fix-12: .default (no per-app choice recorded yet) renders as .ask on the pip (same
    // undecided look as a genuine .ask), but with its own distinct detail/log text so the row
    // never claims macOS is actively prompting when it hasn't decided to yet.
    func testSystemDefaultDetailAndLogPhrase() {
        let vm = makeVM(clipboard: { .systemDefault })
        vm.onAppear()
        XCTAssertEqual(row(vm, .clipboard)?.detail,
                       "No choice yet. macOS may ask when CopyNest first reads the clipboard.")
        XCTAssertEqual(PermissionsViewModel.clipboardLogPhrase(.systemDefault), "not set (system default)")
    }

    // MARK: - 7. Launch-at-login reads OS state, not the stored flag (security: honesty)

    func testLoginItemStatusReflectsOSStateNotFlag() {
        var off = AppSettings.default
        off.launchAtLogin = false
        let vm = makeVM(loginItem: { true }, settings: { off })
        vm.onAppear()
        XCTAssertEqual(row(vm, .launchAtLogin)?.status, .on,
                       "the row reads the live login-item OS state, not settings.launchAtLogin")
    }

    /// The drift the pane exists to expose: the user asked for launch-at-login (the flag/toggle is on)
    /// but the OS no longer has the login item (e.g. removed in System Settings while the app ran). The
    /// row must NOT silently read "on" off the flag; it surfaces attention so the mismatch is visible.
    /// Drives loginItemOn and settings.launchAtLogin apart in the opposite direction from the test above.
    func testLaunchAtLoginDriftShowsAttention() {
        var on = AppSettings.default
        on.launchAtLogin = true
        let vm = makeVM(loginItem: { false }, settings: { on })
        vm.onAppear()
        XCTAssertEqual(row(vm, .launchAtLogin)?.status, .attention,
                       "flag on but OS login item missing is drift, surfaced as attention not a false 'on'")
    }

    /// The other app-managed toggles mirror their settings field 1:1, so the toggle IS their state and a
    /// status pip would be redundant data the UI doesn't independently verify. Only launch-at-login keeps
    /// a live status (its OS login-item read can diverge from the flag). Pins that the pure-mirror rows
    /// carry no computed-but-meaningless status.
    func testPureMirrorToggleRowsHaveNoLiveStatus() {
        let vm = makeVM(loginItem: { true })
        vm.onAppear()
        for id in [PermissionRowID.autoPaste, .captureImages, .touchIDReveal] {
            XCTAssertNil(row(vm, id)?.status, "\(id) mirrors its settings field; no independent status pip")
        }
        XCTAssertNotNil(row(vm, .launchAtLogin)?.status, "launch-at-login keeps its live OS status")
    }

    // MARK: - 8. Watched-folder health summary

    func testWatchedFolderHealthSummary() {
        let vm = makeVM(folders: {
            [WatchedFolderHealth(displayName: "Desktop", isAccessible: true),
             WatchedFolderHealth(displayName: "Downloads", isAccessible: false)]
        })
        vm.onAppear()
        XCTAssertEqual(row(vm, .watchFolders)?.control,
                       .folderHealth(FolderAccessSummary(total: 2, needingAccess: 1)))
    }

    // MARK: - 9-10. Deep-link targets

    func testAccessibilityDeepLinkTarget() {
        let vm = makeVM()
        vm.onAppear()
        XCTAssertEqual(row(vm, .accessibility)?.systemSettingsURL,
                       "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    func testClipboardDeepLinkTarget() {
        let vm = makeVM()
        vm.onAppear()
        let urlString = row(vm, .clipboard)?.systemSettingsURL
        XCTAssertEqual(urlString, PermissionsViewModel.privacyRootURL)
        XCTAssertNotNil(urlString)
        XCTAssertNotNil(URL(string: urlString ?? ""), "the shipped clipboard deep-link must parse")
    }

    // MARK: - 11. Refresh recomputes statuses

    func testRefreshRecomputesStatuses() {
        var granted = false
        let vm = makeVM(accessibility: { granted })
        vm.onAppear()
        XCTAssertEqual(row(vm, .accessibility)?.status, .attention)
        granted = true
        vm.refresh()
        XCTAssertEqual(row(vm, .accessibility)?.status, .on)
    }

    // MARK: - 12. The first read is the baseline, never a detected change (security)

    func testFirstRefreshLogsNoDetectedChange() {
        let spy = PermissionsLogSpy()
        let vm = makeVM(accessibility: { true }, clipboard: { .deny }, log: spy)
        vm.onAppear()
        XCTAssertTrue(spy.messages.isEmpty, "the first read seeds the baseline and logs no change")
    }

    // MARK: - 13-15. A detected change logs exactly once, metadata only (security)

    func testDetectedGrantLogsOnceMetadataOnly() {
        var granted = false
        let spy = PermissionsLogSpy()
        let vm = makeVM(accessibility: { granted }, log: spy)
        vm.onAppear()       // baseline: not granted
        granted = true
        vm.refresh()        // detect the grant
        XCTAssertEqual(spy.entries.count, 1)
        let entry = spy.entries.first
        XCTAssertEqual(entry?.level, .info)
        XCTAssertEqual(entry?.category, "permissions")
        XCTAssertEqual(entry?.message, "Accessibility permission granted")
        XCTAssertFalse(entry?.message.contains("/") ?? true, "no path, no content in the line")
    }

    func testDetectedRevokeLogs() {
        var granted = true
        let spy = PermissionsLogSpy()
        let vm = makeVM(accessibility: { granted }, log: spy)
        vm.onAppear()
        granted = false
        vm.refresh()
        XCTAssertEqual(spy.messages, ["Accessibility permission revoked"])
    }

    func testClipboardAccessChangeLogs() {
        var access = PasteboardAccess.ask
        let spy = PermissionsLogSpy()
        let vm = makeVM(clipboard: { access }, log: spy)
        vm.onAppear()
        access = .deny
        vm.refresh()
        XCTAssertEqual(spy.messages, ["Clipboard access set to never allow"])
    }

    // MARK: - 16. Opening a deep-link opens the URL and logs once, metadata only (security)

    func testOpenSystemSettingsOpensURLAndLogs() {
        var opened: [URL] = []
        let spy = PermissionsLogSpy()
        let vm = makeVM(openURL: { opened.append($0) }, log: spy)
        vm.onAppear()
        guard let accessibilityRow = row(vm, .accessibility) else { return XCTFail("no accessibility row") }
        vm.openSystemSettings(for: accessibilityRow)
        XCTAssertEqual(opened.map(\.absoluteString),
                       ["x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"])
        XCTAssertEqual(spy.messages, ["Opened System Settings: Accessibility"])
    }

    // MARK: - 17. Request triggers the prompt, then re-reads status

    func testRequestAccessibilityCallsPromptThenRefreshes() {
        var promptCalls = 0
        var granted = false
        let vm = makeVM(accessibility: { granted }, requestPrompt: {
            promptCalls += 1; granted = true; return true
        })
        vm.onAppear()
        XCTAssertEqual(row(vm, .accessibility)?.status, .attention)
        vm.requestAccessibility()
        XCTAssertEqual(promptCalls, 1)
        XCTAssertEqual(row(vm, .accessibility)?.status, .on, "status re-reads after the prompt")
    }

    // MARK: - 18. Ignored-apps count from settings (metadata only, never the bundle ids)

    func testIgnoredAppsCountFromSettings() {
        var settings = AppSettings.default
        settings.deniedBundleIDs = ["a.b.c", "d.e.f", "g.h.i"]
        let vm = makeVM(settings: { settings })
        vm.onAppear()
        XCTAssertEqual(row(vm, .ignoredApps)?.control, .ignoreCount(3))
    }

    // MARK: - 19. No row carries clipboard content; no new persisted setting (security guard)

    func testNoRowCarriesClipboardContentAndNoNewSettingsField() {
        // Sentinels in the only two settings-derived inputs that COULD leak a string: a denied bundle
        // id and a watched-folder display name. The pane must surface counts/health, never the names.
        var settings = AppSettings.default
        settings.deniedBundleIDs = ["com.secret.app.SHOULD_NOT_APPEAR"]
        let vm = makeVM(
            folders: { [WatchedFolderHealth(displayName: "SHOULD_NOT_APPEAR_FOLDER", isAccessible: false)] },
            settings: { settings }
        )
        vm.onAppear()
        for r in vm.sections.flatMap(\.rows) {
            let fields = [r.title, r.detail, r.logName, r.systemSettingsURL ?? ""].joined(separator: " ")
            XCTAssertFalse(fields.contains("SHOULD_NOT_APPEAR"),
                           "row \(r.id) leaked a settings-derived string into a label")
        }
        // The ignore row exposes the COUNT only.
        XCTAssertEqual(row(vm, .ignoredApps)?.control, .ignoreCount(1))

        // The pane adds no new persisted field: AppSettings still decodes from an empty blob
        // (back-compat), so nothing the pane reads became a required key.
        XCTAssertNoThrow(try JSONDecoder().decode(AppSettings.self, from: Data("{}".utf8)))
    }
}
#endif
