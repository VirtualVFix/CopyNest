// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
@testable import CopyNestCore

/// fix-22 item 3(a) (watcher reads the file bytes before the size check). `ingest` does
/// `Data(contentsOf:)` and only THEN compares `data.count` to the cap, so a multi-GB screenshot is
/// fully loaded into memory just to be rejected. The size check must be made from the file's
/// ATTRIBUTE size (which `awaitStableSize` already reads) BEFORE any byte read.
///
/// A real `Data(contentsOf:)` isn't observable without a filesystem seam, and the tests must not
/// create huge real files, so this pins the pure read-decision the fix will EXTRACT:
/// `ScreenshotWatcher.shouldReadBytes(forAttributeSize:maxImageBytes:)`. That symbol does not exist
/// yet -> COMPILE-FAIL red until the green step adds it and gates the read on it (the ingest
/// oversize check is a strict `>`, so equal-to-cap is within bounds).
final class ScreenshotWatcherSizeGateTests: XCTestCase {

    func testOverCapAttributeSizeIsNotRead() {
        // Just over the cap: the watcher must decide NOT to read the bytes from the attribute size
        // alone, so a multi-GB file is never loaded into memory.
        XCTAssertFalse(ScreenshotWatcher.shouldReadBytes(forAttributeSize: 4097, maxImageBytes: 4096),
                       "an over-cap file must be rejected from its attribute size, before any read")
    }

    func testAtCapAttributeSizeIsRead() {
        XCTAssertTrue(ScreenshotWatcher.shouldReadBytes(forAttributeSize: 4096, maxImageBytes: 4096),
                      "a file exactly at the cap is within bounds and may be read")
    }

    func testUnderCapAttributeSizeIsRead() {
        XCTAssertTrue(ScreenshotWatcher.shouldReadBytes(forAttributeSize: 1024, maxImageBytes: 4096),
                      "a file under the cap may be read")
    }

    // MARK: - coverage: degenerate sizes

    // A zero-byte attribute size passes the `<=` gate (it is not an oversize). The size gate is only
    // the oversize guard; the empty/not-yet-flushed case is handled separately by awaitStableSize,
    // which requires `first > 0`. Pin that shouldReadBytes itself does NOT reject an empty file.
    func testZeroAttributeSizeIsWithinBounds() {
        XCTAssertTrue(ScreenshotWatcher.shouldReadBytes(forAttributeSize: 0, maxImageBytes: 4096),
                      "the size gate treats an empty file as in-bounds; emptiness is awaitStableSize's job")
    }

    // A negative attribute size (nonsensical; FileManager never yields one, but the parameter is a
    // plain Int) still satisfies `<= cap`, so the gate returns true. Documents that the gate does not
    // special-case negatives -- the post-read `data.count > cap` backstop and awaitStableSize's
    // `first > 0` are the real guards. Not a bug: an impossible input maps to the read path, where
    // downstream checks catch it.
    func testNegativeAttributeSizeIsWithinBounds() {
        XCTAssertTrue(ScreenshotWatcher.shouldReadBytes(forAttributeSize: -1, maxImageBytes: 4096),
                      "a negative size is <= cap, so the gate returns true; downstream checks handle the impossible input")
    }

    // A zero cap rejects any positive size and admits only a zero size (`<=`). Pins the max=0 edge.
    func testZeroMaxRejectsPositiveAdmitsZero() {
        XCTAssertFalse(ScreenshotWatcher.shouldReadBytes(forAttributeSize: 1, maxImageBytes: 0),
                       "with a zero cap, any positive-size file is oversized")
        XCTAssertTrue(ScreenshotWatcher.shouldReadBytes(forAttributeSize: 0, maxImageBytes: 0),
                      "a zero-size file is not greater than a zero cap")
    }

    // MARK: - coverage: attributeSize's error path (unstatable file)

    // `attributeSize` is private, but its nil (unstatable) result is observable through the shared
    // `awaitStableSize`: a missing file can't be stat'd, so the first size read fails and the stable
    // check returns false (the ingest pre-gate then falls through to the byte-read backstop, which
    // also fails for a missing file). Pins the error path's fail-closed direction for the stable check.
    func testAwaitStableSizeReturnsFalseForMissingFile() async {
        let missing = FileManager.default.temporaryDirectory
            .appendingPathComponent("copynest-nonexistent-\(UUID().uuidString).png")
        let stable = await ScreenshotWatcher.awaitStableSize(at: missing)
        XCTAssertFalse(stable, "an unstatable (missing) file is never treated as size-stable")
    }
}
#endif
