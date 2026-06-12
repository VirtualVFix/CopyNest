// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import CoreGraphics
import XCTest
@testable import CopyNestCore

/// The recording heuristic is an AND of two facts about a window: a non-`.none`
/// sharing state *and* an owner name matching a known screen-recorder. These
/// tests pin that conjunction (and the graceful handling of malformed entries)
/// against the pure `detect(windows:)` decision, no live CGWindowList needed.
@MainActor
final class ScreenRecordingDetectorTests: XCTestCase {
    private let sharingKey = kCGWindowSharingState as String
    private let ownerKey = kCGWindowOwnerName as String
    private let nonNoneSharing = Int(CGWindowSharingType.readOnly.rawValue)
    private let noneSharing = Int(CGWindowSharingType.none.rawValue)

    func testHintOwnerWithSharingDetected() {
        let windows = [[ownerKey: "QuickTime Player", sharingKey: nonNoneSharing] as [String: Any]]
        XCTAssertTrue(ScreenRecordingDetector.detect(windows: windows))
    }

    func testUnknownOwnerWithSharingNotDetected() {
        let windows = [[ownerKey: "Finder", sharingKey: nonNoneSharing] as [String: Any]]
        XCTAssertFalse(ScreenRecordingDetector.detect(windows: windows))
    }

    func testHintOwnerWithNoneSharingNotDetected() {
        // Locks the AND: a recorder-named owner that is not sharing must not trip.
        let windows = [[ownerKey: "OBS", sharingKey: noneSharing] as [String: Any]]
        XCTAssertFalse(ScreenRecordingDetector.detect(windows: windows))
    }

    func testEmptyWindowListNotDetected() {
        XCTAssertFalse(ScreenRecordingDetector.detect(windows: []))
    }

    func testMissingKeysNotDetected() {
        let windows: [[String: Any]] = [
            [:],
            [ownerKey: "Loom"],
            [sharingKey: nonNoneSharing]
        ]
        XCTAssertFalse(ScreenRecordingDetector.detect(windows: windows))
    }
}
#endif
