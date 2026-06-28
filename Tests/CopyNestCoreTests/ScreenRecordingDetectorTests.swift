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

    // MARK: - ui-15: the preflight gate (no launch probe when ungranted)

    /// A window-list provider that counts how many times it was asked, so a test can prove the
    /// detector never probed the window list. Returns a canned list for the granted path.
    private final class WindowListSpy {
        private(set) var callCount = 0
        private let windows: [[String: Any]]
        init(windows: [[String: Any]] = []) { self.windows = windows }
        func provide() -> [[String: Any]] {
            callCount += 1
            return windows
        }
    }

    // S1 (SECURITY): when the preflight is DENIED, start() returns false WITHOUT touching the window
    // list (no probe, no prompt) and isRecording stays false. This is the launch-probe that ui-15
    // removes.
    func testPreflightDeniedDoesNotProbeWindowList() {
        let spy = WindowListSpy()
        let detector = ScreenRecordingDetector(preflight: { false }, windowListProvider: { spy.provide() })
        let started = detector.start()
        XCTAssertFalse(started, "an ungranted preflight refuses to start")
        XCTAssertEqual(spy.callCount, 0, "a denied preflight must never probe the window list")
        XCTAssertFalse(detector.isRecording)
    }

    // S2: with the preflight granted and a recorder-named shared window present, start() returns
    // true and (after the synchronous first update) isRecording is true.
    func testPreflightGrantedStartsAndDetects() {
        let recorder: [[String: Any]] = [[ownerKey: "QuickTime Player", sharingKey: nonNoneSharing]]
        let spy = WindowListSpy(windows: recorder)
        let detector = ScreenRecordingDetector(preflight: { true }, windowListProvider: { spy.provide() })
        let started = detector.start()
        XCTAssertTrue(started, "a granted preflight starts the detector")
        XCTAssertGreaterThanOrEqual(spy.callCount, 1, "the granted path reads the window list")
        XCTAssertTrue(detector.isRecording, "a recorder-named shared window is detected")
        detector.stop()
    }

    // Bug D: requestAccess() forwards to the injected request closure (CGRequestScreenCaptureAccess
    // in production, which shows the system prompt + registers the app) and returns its result, so
    // the "Grant access" notice action can actually trigger the grant, not only deep-link.
    func testRequestAccessForwardsToInjectedRequestAndReturnsResult() {
        final class Counter { var calls = 0 }
        let counter = Counter()
        let granting = ScreenRecordingDetector(preflight: { false },
                                               request: { counter.calls += 1; return true })
        XCTAssertTrue(granting.requestAccess(), "returns the request closure's result")
        XCTAssertEqual(counter.calls, 1, "the grant request is actually invoked")

        let denying = ScreenRecordingDetector(preflight: { false }, request: { false })
        XCTAssertFalse(denying.requestAccess(), "a denied grant returns false so the caller can fall back")
    }

    // S3: start() is idempotent while running. A second start() returns true without re-fetching the
    // window list (the timer is already up).
    func testStartIsIdempotentWhenRunning() {
        let spy = WindowListSpy()
        let detector = ScreenRecordingDetector(preflight: { true }, windowListProvider: { spy.provide() })
        XCTAssertTrue(detector.start())
        let afterFirst = spy.callCount
        XCTAssertTrue(detector.start(), "a second start while running is a no-op true")
        XCTAssertEqual(spy.callCount, afterFirst, "an already-running detector does not re-probe")
        detector.stop()
    }
}
#endif
