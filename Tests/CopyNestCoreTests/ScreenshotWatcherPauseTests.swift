// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import CryptoKit
@testable import CopyNestCore

/// fix-15 (pause semantics) SECURITY PINS for the folder-watch path. Pause is a user consent
/// boundary (CLAUDE.md §6): while the menu says Paused, CopyNest must not put ANYTHING on the
/// record, and the poller already honors that. The screenshot watcher must honor it too --
/// (1) it ingests nothing while paused, (2) files that appeared during the pause are not
/// retroactively ingested on resume (mirror the poller: off the record), and (3) an ingest whose
/// stable-size wait overlapped the pause re-checks the paused state before storing and aborts.
///
/// These drive a new `ScreenshotWatcher.setPaused(_:)` seam that does not exist yet, so until the
/// green step adds it the file will not compile -- that is the intended red for the new API.
final class ScreenshotWatcherPauseTests: XCTestCase {

    // (1) While paused, a newly written screenshot must not be ingested at all.
    func testWatcherIngestsNothingWhilePaused() async throws {
        let (watcher, folder, store, tmp) = try makeWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        await watcher.setPaused(true)

        let target = tmp.appendingPathComponent("shot-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: target, options: .atomic)
        await watcher.pumpForTesting(folderID: folder.id)

        let inserted = await store.captured
        XCTAssertTrue(inserted.isEmpty, "a screenshot that appears while paused must not be ingested")
    }

    // (2) A file that appeared DURING the pause is not retroactively ingested on resume, and the
    // watcher still ingests a genuinely new file copied AFTER resume. This mirrors the poller
    // re-syncing its baseline on resume: resume must re-baseline the folder's seen set so pause-era
    // files are dropped, not replayed.
    func testFileFromPauseIsNotIngestedAfterResumeButNewFileIs() async throws {
        let (watcher, folder, store, tmp) = try makeWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        await watcher.setPaused(true)

        // Appears while paused. No pump fires during the pause (nothing observes it yet).
        let pauseEra = tmp.appendingPathComponent("paused-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: pauseEra, options: .atomic)

        await watcher.setPaused(false) // resume
        await watcher.pumpForTesting(folderID: folder.id)

        let afterResume = await store.captured
        XCTAssertTrue(afterResume.isEmpty, "a file that appeared while paused must NOT be ingested on resume")

        // A genuine new copy after resume is captured normally: resume actually resumed.
        let fresh = tmp.appendingPathComponent("fresh-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 2048).write(to: fresh, options: .atomic)
        await watcher.pumpForTesting(folderID: folder.id)

        let final = await store.captured
        XCTAssertEqual(final.count, 1, "a screenshot copied after resume is ingested; only the pause-era file was dropped")
        XCTAssertEqual(final.first?.primaryType, .image)
    }

    // (3) An ingest already past the stable-size wait must re-check the paused state before storing.
    // The pump enters unpaused, gets into awaitStableSize's window, then a pause lands mid-flight;
    // when the stable wait returns the ingest must abort instead of storing.
    func testMidFlightIngestAbortsWhenPausedDuringStableWait() async throws {
        let (watcher, folder, store, tmp) = try makeWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        let target = tmp.appendingPathComponent("inflight-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: target, options: .atomic)

        // Drive the event without awaiting: handleEvent enters unpaused and its child task suspends
        // inside awaitStableSize's 250 ms window (the actor is free while withTaskGroup awaits).
        let pump = Task { await watcher.pumpForTesting(folderID: folder.id) }
        try? await Task.sleep(nanoseconds: 20_000_000) // well inside the 250 ms stable-size window
        await watcher.setPaused(true)                   // pause lands mid-flight, during the wait
        await pump.value

        let inserted = await store.captured
        XCTAssertTrue(inserted.isEmpty, "an ingest whose stable-size wait overlapped a pause must re-check and abort before storing")
    }

    // fix-15 idempotency: `setPaused(true)` twice is the same as once (handleEvent is already
    // gated), and a resume after a repeated pause still re-baselines so a pause-era file is dropped
    // and a genuinely new file after resume is ingested. Mirrors the poller's pause-idempotency pin.
    func testWatcherDoublePauseThenResumeDropsPauseEraFileAndIngestsNewOne() async throws {
        let (watcher, folder, store, tmp) = try makeWatcher()
        defer { try? FileManager.default.removeItem(at: tmp) }

        await watcher.setPaused(true)
        await watcher.setPaused(true) // idempotent second pause

        let pauseEra = tmp.appendingPathComponent("paused-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: pauseEra, options: .atomic)

        await watcher.setPaused(false) // resume re-baselines the seen set past the pause-era file
        await watcher.pumpForTesting(folderID: folder.id)
        let afterResume = await store.captured
        XCTAssertTrue(afterResume.isEmpty, "a pause-era file must be dropped on resume even after a repeated pause")

        let fresh = tmp.appendingPathComponent("fresh-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 2048).write(to: fresh, options: .atomic)
        await watcher.pumpForTesting(folderID: folder.id)
        let final = await store.captured
        XCTAssertEqual(final.count, 1, "a file written after resume ingests normally")
        XCTAssertEqual(final.first?.primaryType, .image)
    }

    // (4) fix-15 follow-up: the folder can be unlistable (permission hiccup, transient FS blip)
    // exactly at resume time, not just paused. The old code zeroed `lastSeen` whenever the listing
    // threw (an error and a genuinely empty folder both read back as []), so the first successful
    // listing after the folder recovers diffs against an empty baseline and treats every file that
    // was already sitting there -- including the pause-era one -- as newly seen. Failure direction
    // must always be "drop", never "replay": keep the pre-pause `lastSeen` while unlistable, and let
    // the first successful listing after recovery adopt itself as the baseline (ingesting nothing).
    func testResumeOverUnlistableFolderDoesNotReplayPauseEraFileOnceListable() async throws {
        let (watcher, folder, store, tmp) = try makeWatcher()
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)
            try? FileManager.default.removeItem(at: tmp)
        }

        await watcher.setPaused(true)

        // Appears while paused, sitting inside the folder we're about to make unlistable.
        let pauseEra = tmp.appendingPathComponent("paused-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 1024).write(to: pauseEra, options: .atomic)

        // Folder is unlistable exactly at resume time: chmod 000 blocks readdir for the owner too.
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: tmp.path)
        await watcher.setPaused(false) // resume: the re-baseline listing throws here

        // Folder recovers.
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tmp.path)

        // First successful listing since the failed resume must adopt itself as the baseline, not
        // replay the pause-era file that was sitting there the whole time.
        await watcher.pumpForTesting(folderID: folder.id)
        let afterRecovery = await store.captured
        XCTAssertTrue(afterRecovery.isEmpty, "a pause-era file must not be ingested once an unlistable-at-resume folder recovers")

        // A genuinely new file written after the rebaseline pump is still ingested normally.
        let fresh = tmp.appendingPathComponent("fresh-\(UUID().uuidString).png")
        try makeFakePNG(byteCount: 2048).write(to: fresh, options: .atomic)
        await watcher.pumpForTesting(folderID: folder.id)
        let final = await store.captured
        XCTAssertEqual(final.count, 1, "a file written after the rebaseline pump is ingested normally")
        XCTAssertEqual(final.first?.primaryType, .image)
    }

    private func makeWatcher() throws -> (ScreenshotWatcher, WatchedFolder, FakeStore, URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("copynest-pause-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let store = FakeStore()
        let coordinator = CaptureCoordinator(
            settings: .default,
            store: store,
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        )
        let folder = WatchedFolder(displayName: tmp.lastPathComponent, bookmarkData: Data())
        let watcher = ScreenshotWatcher(coordinator: coordinator, settings: .default, directURL: tmp, folder: folder)
        return (watcher, folder, store, tmp)
    }
}

private actor FakeStore: ClipStoring {
    private(set) var captured: [ClipItem] = []
    private var lastHash: Data?

    func insert(_ item: ClipItem) async throws {
        captured.append(item)
        lastHash = item.contentHash
    }
    func recentHash() async -> Data? { lastHash }
    func touchLastSeen(hash: Data, charCount: Int?, maskHead: String?, maskTail: String?) async throws {}
    func enforceCapacity(maxItems: Int) async throws -> [UUID] { [] }
    func purgeExpired(now: Date) async throws -> [UUID] { [] }
    func attachOCRText(itemID: UUID, text: String, now: Date) async throws -> Bool { false }
}
#endif
