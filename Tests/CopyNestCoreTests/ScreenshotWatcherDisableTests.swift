// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import CryptoKit
@testable import CopyNestCore

/// fix-22 item 3(b) (watcher ignores disable mid-flight). fix-15 established the single ingest
/// recheck point (isPaused, re-checked after awaitStableSize). Capture disabled mid-flight (the user
/// turns folder-watch off while a file stabilizes) is the SAME race and must abort at the SAME seam,
/// not add a second. This drives the OUTCOME (disable between stabilization and ingest -> no ingest),
/// leaving the mechanism (enabled-flag / folderStates / isStarted) to the green step. It is RED
/// against the current code, which rechecks only `!isPaused`. Mirrors
/// `ScreenshotWatcherPauseTests.testMidFlightIngestAbortsWhenPausedDuringStableWait`.
final class ScreenshotWatcherDisableTests: XCTestCase {

    // An ingest already past the stable-size wait must re-check that capture is still enabled before
    // storing. The pump enters enabled, suspends inside awaitStableSize's window, capture is disabled
    // mid-flight (folder-watch turned off); when the wait returns the ingest must abort, not store.
    func testMidFlightIngestAbortsWhenCaptureDisabledDuringStableWait() async throws {
        let (watcher, folder, store, tmp) = try makeEnabledWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let target = tmp.appendingPathComponent("inflight-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: target, options: .atomic)

        // Drive the event without awaiting: its child task suspends inside awaitStableSize's 250 ms
        // window (the actor is free while withTaskGroup awaits), so the disable can land mid-flight.
        let pump = Task { await watcher.pumpForTesting(folderID: folder.id) }
        try? await Task.sleep(nanoseconds: 20_000_000) // well inside the 250 ms stable-size window
        await watcher.updateSettings(disabledSettings) // capture disabled mid-flight, during the wait
        await pump.value

        let inserted = await store.captured
        XCTAssertTrue(inserted.isEmpty,
                      "an ingest whose stable-size wait overlapped a capture-disable must re-check and abort before storing")
    }

    // Control: with capture left enabled, the same pump ingests the file. Proves the disable test
    // above is non-vacuous (an enabled watcher genuinely stores, so an empty store means the disable
    // recheck fired, not that ingestion never happens).
    func testEnabledWatcherIngestsNormally() async throws {
        let (watcher, folder, store, tmp) = try makeEnabledWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let target = tmp.appendingPathComponent("normal-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: target, options: .atomic)
        await watcher.pumpForTesting(folderID: folder.id)

        let inserted = await store.captured
        XCTAssertEqual(inserted.count, 1, "an enabled watcher ingests a new screenshot")
        XCTAssertEqual(inserted.first?.primaryType, .image)
    }

    // Level-triggered recheck: the guard reads captureEnabledSinceLastUpdate's CURRENT value, not a
    // snapshot taken when the ingest started. A disable immediately followed by a re-enable during
    // the stable-size wait leaves the flag true at the recheck, so the ingest PROCEEDS. Contrast the
    // disable-only test above (flag false -> abort). This pins last-writer-wins semantics of the flag.
    func testMidFlightDisableThenReEnableIngests() async throws {
        let (watcher, folder, store, tmp) = try makeEnabledWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let target = tmp.appendingPathComponent("reenable-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: target, options: .atomic)

        let pump = Task { await watcher.pumpForTesting(folderID: folder.id) }
        try? await Task.sleep(nanoseconds: 20_000_000) // inside the 250 ms stable-size window
        await watcher.updateSettings(disabledSettings)  // disable mid-flight...
        await watcher.updateSettings(enabledSettings)   // ...then re-enable, both before the recheck
        await pump.value

        let inserted = await store.captured
        XCTAssertEqual(inserted.count, 1,
                       "the recheck reads the latest capture-enabled state (re-enabled), so the in-flight ingest proceeds")
    }

    // The recheck is a conjunction (`!isPaused && captureEnabledSinceLastUpdate`): even after a
    // re-enable restores the capture flag, an active pause still aborts the in-flight ingest. Pins
    // that the pause arm dominates a restored enable flag -- the two guards are independent.
    func testMidFlightReEnableButPausedStillAborts() async throws {
        let (watcher, folder, store, tmp) = try makeEnabledWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let target = tmp.appendingPathComponent("reenable-paused-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: target, options: .atomic)

        let pump = Task { await watcher.pumpForTesting(folderID: folder.id) }
        try? await Task.sleep(nanoseconds: 20_000_000)
        await watcher.updateSettings(disabledSettings)
        await watcher.updateSettings(enabledSettings)   // capture flag restored to true...
        await watcher.setPaused(true)                   // ...but a pause lands too
        await pump.value

        let inserted = await store.captured
        XCTAssertTrue(inserted.isEmpty,
                      "an active pause aborts the ingest even when the capture-enabled flag was restored")
    }

    // End-to-end consent boundary (§6): once the user turns folder-watch off through settings, a
    // brand-new screenshot must not be stored. The control ingest proves the watcher was live, so an
    // unchanged count after the disable means the disable, not a dead watcher, stopped ingestion.
    func testDisabledWatcherIngestsNoNewCopy() async throws {
        let (watcher, folder, store, tmp) = try makeEnabledWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let first = tmp.appendingPathComponent("first-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: first, options: .atomic)
        await watcher.pumpForTesting(folderID: folder.id)
        let afterControl = await store.captured
        XCTAssertEqual(afterControl.count, 1, "control: an enabled watcher ingests")

        await watcher.updateSettings(disabledSettings)

        let second = tmp.appendingPathComponent("second-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 2048).write(to: second, options: .atomic)
        await watcher.pumpForTesting(folderID: folder.id)

        let afterDisable = await store.captured
        XCTAssertEqual(afterDisable.count, 1,
                       "no new screenshot is stored once folder-watch is disabled through settings")
    }

    private var disabledSettings: AppSettings {
        var settings = AppSettings.default
        settings.screenshotAutoCaptureEnabled = false
        return settings
    }

    private var enabledSettings: AppSettings {
        var settings = AppSettings.default
        settings.screenshotAutoCaptureEnabled = true
        return settings
    }

    // A watcher built with folder-watch ENABLED (unlike the pause harness's `.default`, which has
    // screenshotAutoCaptureEnabled == false), so a mid-flight `updateSettings` disable is a real
    // enabled -> disabled transition.
    private func makeEnabledWatcher() throws -> (ScreenshotWatcher, WatchedFolder, DisableFakeStore, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("copynest-disable-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let settings = enabledSettings
        let store = DisableFakeStore()
        let coordinator = CaptureCoordinator(
            settings: settings,
            store: store,
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        )
        let folder = WatchedFolder(displayName: tmp.lastPathComponent, bookmarkData: Data())
        let watcher = ScreenshotWatcher(coordinator: coordinator, settings: settings, directURL: tmp, folder: folder)
        return (watcher, folder, store, tmp)
    }
}

private actor DisableFakeStore: ClipStoring {
    private(set) var captured: [ClipItem] = []

    func insertOrBump(_ item: ClipItem, now: Date) async throws -> InsertOutcome {
        captured.append(item)
        return .inserted(purgedExpiredTwin: nil)
    }
    func enforceCapacity(maxItems: Int) async throws -> [UUID] { [] }
    func purgeExpired(now: Date) async throws -> [UUID] { [] }
    func attachOCRText(itemID: UUID, text: String, now: Date) async throws -> Bool { false }
}
#endif
