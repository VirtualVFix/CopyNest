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

    // MARK: - fix-10: stop() resets isRecording (root cause F4)

    // S4 (SECURITY): stop() must reset isRecording to false. Before this fix the panel's
    // stop() (fired on every panel hide, AppDelegate.swift onHide) never cleared the flag, so
    // the popover's refreshMenuBarCount -- which reads a STOPPED detector's isRecording -- could
    // see a stale `true` from a recording that ended, masking rows that no longer need masking
    // (a UX/trust bug, not a leak) or, if the panel later starts fresh while the recording is
    // actually still live, a stale FALSE risks an unmasked read. Either way, "stopped" must mean
    // "no live signal," never "whatever the last poll said."
    func testStopResetsIsRecordingToFalse() {
        let recorder: [[String: Any]] = [[ownerKey: "QuickTime Player", sharingKey: nonNoneSharing]]
        let detector = ScreenRecordingDetector(preflight: { true }, windowListProvider: { recorder })
        XCTAssertTrue(detector.start())
        XCTAssertTrue(detector.isRecording, "precondition: a recorder-named shared window is detected")

        detector.stop()

        XCTAssertFalse(detector.isRecording, "stop() must clear isRecording, not just the timer")
    }

    // A stop() while nothing was recording is a no-op on the flag (already false): guards the
    // "only reset when true" detail so the removeDuplicates sink downstream never logs a phantom
    // "cleared" transition for a stop that changed nothing.
    func testStopWhileNotRecordingStaysFalse() {
        let detector = ScreenRecordingDetector(preflight: { true }, windowListProvider: { [] })
        XCTAssertTrue(detector.start())
        XCTAssertFalse(detector.isRecording)

        detector.stop()

        XCTAssertFalse(detector.isRecording)
    }

    // MARK: - fix-10: probeNow(), the one-shot popover-open refresh (Decision 3)

    // A denied preflight returns the CURRENT value without touching the window list -- the same
    // ui-15 no-probe guard start() already applies -- so probeNow() can never be the channel that
    // leaks "something is on the pasteboard/screen" via a permission side effect.
    func testProbeNowWithDeniedPreflightDoesNotProbeWindowList() {
        let spy = WindowListSpy()
        let detector = ScreenRecordingDetector(preflight: { false }, windowListProvider: { spy.provide() })

        detector.probeNow()

        XCTAssertEqual(spy.callCount, 0, "a denied preflight must never probe the window list")
        XCTAssertFalse(detector.isRecording)
    }

    // A granted preflight does exactly one fetch and updates isRecording from it -- this is the
    // "fresh read at popover-open" Decision 3 chose over a lifecycle-managed timer.
    func testProbeNowWithGrantedPreflightProbesOnceAndUpdates() {
        let recorder: [[String: Any]] = [[ownerKey: "OBS", sharingKey: nonNoneSharing]]
        let spy = WindowListSpy(windows: recorder)
        let detector = ScreenRecordingDetector(preflight: { true }, windowListProvider: { spy.provide() })

        detector.probeNow()

        XCTAssertEqual(spy.callCount, 1, "a granted preflight probes the window list exactly once")
        XCTAssertTrue(detector.isRecording, "the fresh probe reflects the current recorder-shared window")
    }

    // probeNow() works independently of start()/stop(): a popover-only session (the detector
    // never started because no panel opened) still gets a live read on open.
    func testProbeNowWorksWithoutStartHavingRun() {
        let recorder: [[String: Any]] = [[ownerKey: "Loom", sharingKey: nonNoneSharing]]
        let detector = ScreenRecordingDetector(preflight: { true }, windowListProvider: { recorder })
        XCTAssertFalse(detector.isRecording, "precondition: never started")

        detector.probeNow()

        XCTAssertTrue(detector.isRecording, "a one-shot probe detects a live recording with no prior start()")
    }

    /// A window-list provider whose returned windows can change between calls, so a test can
    /// drive a recording that ENDS across successive probes (the fixed WindowListSpy above
    /// can't). Reference type so the escaping provider closure sees the latest `windows`.
    private final class MutableWindowListSpy {
        var windows: [[String: Any]]
        init(windows: [[String: Any]]) { self.windows = windows }
        func provide() -> [[String: Any]] { windows }
    }

    // The "stale-false is covered by the probe at each surface open" half of Decision 3: because
    // probeNow() re-reads the LIVE window list on every popover open, a recording that ENDED
    // between opens un-masks -- a fresh probe takes isRecording true -> false. This is the ONLY
    // test that drives update()'s down-transition through probeNow: stop() clears the flag by a
    // direct assignment (a different path), and every other probe/start test only goes
    // false -> true, so without this the popover could keep reporting a recording that is over.
    func testProbeNowClearsStaleRecordingWhenRecorderEnded() {
        let recorder: [[String: Any]] = [[ownerKey: "OBS", sharingKey: nonNoneSharing]]
        let spy = MutableWindowListSpy(windows: recorder)
        let detector = ScreenRecordingDetector(preflight: { true }, windowListProvider: { spy.provide() })

        detector.probeNow()
        XCTAssertTrue(detector.isRecording, "precondition: the first probe sees the live recorder")

        spy.windows = []                       // the recording ended between two popover opens
        detector.probeNow()

        XCTAssertFalse(detector.isRecording,
                       "a fresh probe reflects current truth: a gone recorder clears the stale true")
    }
}
#endif
