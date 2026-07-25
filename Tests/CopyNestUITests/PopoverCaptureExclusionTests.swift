// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import AppKit
@testable import CopyNestCore
@testable import CopyNestUI

/// fix-22 item 4 (one-frame capture-exclusion gap on popover show). The popover carries clipboard
/// content, so it must get the SAME screen-capture exclusion as the panel, applied as early as its
/// window exists. Today `MenuBarController.popoverDidShow` applies `sharingType` AFTER the window is
/// on screen, and the mapping (`allowsCaptureOfProtectedWindows ? .readOnly : .none`) is duplicated
/// inline in both `PanelWindow` and the popover -- a hand-inlined `.none` in any new window path is
/// the risk.
///
/// The AppKit lifecycle (when the popover's backing window first exists) is not unit-reachable
/// without a live status item, so the EARLIEST-application timing is verified in the signed app (the
/// plan's "4 is verified in the signed app"). What IS pinnable is the policy ROUTING: a single
/// choke point every capture-protected window derives its sharingType from, sourced from
/// `ScreenCapturePolicy`, never a hard-coded `.none`. These drive that helper --
/// `ScreenCaptureExclusion.sharingType` / `.apply(to:)` -- which does not exist yet, so this file is
/// COMPILE-FAIL red until the green step adds it and routes the popover (and the panel) through it.
@MainActor
final class PopoverCaptureExclusionTests: XCTestCase {

    // Recomputed independently of ScreenCaptureExclusion so the tests below cross-check the
    // production mapping rather than restate it as a shared constant.
    private var expectedSharingType: NSWindow.SharingType {
        ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none
    }

    // The exclusion's sharingType is derived from ScreenCapturePolicy, so debug automation's opt-in
    // still flips it to .readOnly and release stays .none -- it is never a hard-coded constant that
    // ignores the policy. Matches the panel's `testPanelWindowFlagsLockTheGhostingFix` discipline.
    func testSharingTypeRoutesThroughScreenCapturePolicy() {
        XCTAssertEqual(ScreenCaptureExclusion.sharingType, expectedSharingType,
                       "the capture exclusion must follow ScreenCapturePolicy, not hard-code .none")
    }

    // Applying the exclusion to a window sets its sharingType to the policy-derived value, so any
    // window path (panel, popover, or a future one) routes through this ONE helper.
    func testApplyExcludesWindowFromCapture() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.borderless], backing: .buffered, defer: true
        )
        ScreenCaptureExclusion.apply(to: window)

        XCTAssertEqual(window.sharingType, expectedSharingType,
                       "apply(to:) excludes the window from screen capture via the policy-derived type")
    }

    // MARK: - coverage: the DEBUG opt-in actually flips the derived sharingType

    // Drive the ScreenCapturePolicy input (its UserDefaults flag) and prove the exclusion follows it
    // both ways. In DEBUG: opting in makes sharingType/apply(to:) resolve to .readOnly (so UI
    // automation can screenshot the protected window), and clearing the opt-in returns .none. In a
    // RELEASE build the opt-in is compiled out, so even with the flag set the type stays .none -- the
    // hard-wired protection with no escape hatch (§6.5). The suite runs debug, so the #else arm is a
    // compile-correct pin for a `-c release` run, not exercised here.
    func testDebugOptInFlipsSharingTypeElseReleaseStaysProtected() {
        let key = ScreenCapturePolicy.userDefaultsKey
        let prior = UserDefaults.standard.object(forKey: key)
        addTeardownBlock {
            if let prior {
                UserDefaults.standard.set(prior, forKey: key)
            } else {
                UserDefaults.standard.removeObject(forKey: key)
            }
        }

        // ScreenCapturePolicy also ORs in COPYNEST_DEBUG_ALLOW_SCREEN_CAPTURE, so a ui-automation
        // environment that happens to export it would make the "cleared opt-in restores protection"
        // assertions below fail spuriously. Neutralize it for this test only, restored after.
        let envKey = ScreenCapturePolicy.environmentKey
        let priorEnv = ProcessInfo.processInfo.environment[envKey]
        unsetenv(envKey)
        addTeardownBlock {
            if let priorEnv {
                setenv(envKey, priorEnv, 1)
            } else {
                unsetenv(envKey)
            }
        }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10),
            styleMask: [.borderless], backing: .buffered, defer: true
        )

        #if DEBUG
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertTrue(ScreenCapturePolicy.allowsCaptureOfProtectedWindows,
                      "the UserDefaults opt-in enables capture in a debug build")
        XCTAssertEqual(ScreenCaptureExclusion.sharingType, .readOnly,
                       "with the debug opt-in on, the exclusion resolves to .readOnly")
        ScreenCaptureExclusion.apply(to: window)
        XCTAssertEqual(window.sharingType, .readOnly, "apply(to:) honors the debug opt-in")

        UserDefaults.standard.removeObject(forKey: key)
        XCTAssertFalse(ScreenCapturePolicy.allowsCaptureOfProtectedWindows,
                       "clearing the opt-in restores protection")
        XCTAssertEqual(ScreenCaptureExclusion.sharingType, .none,
                       "with no opt-in, the exclusion resolves to .none")
        ScreenCaptureExclusion.apply(to: window)
        XCTAssertEqual(window.sharingType, .none, "apply(to:) re-excludes once the opt-in is cleared")
        #else
        UserDefaults.standard.set(true, forKey: key)
        XCTAssertFalse(ScreenCapturePolicy.allowsCaptureOfProtectedWindows,
                       "release has no opt-in: the flag cannot enable capture")
        XCTAssertEqual(ScreenCaptureExclusion.sharingType, .none,
                       "release protection is hard-wired to .none")
        ScreenCaptureExclusion.apply(to: window)
        XCTAssertEqual(window.sharingType, .none, "release apply(to:) is always .none")
        #endif
    }
}
#endif
