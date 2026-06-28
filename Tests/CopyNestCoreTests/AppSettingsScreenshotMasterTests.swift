// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// ui-16 / bug G: the menu-bar "capture screenshots & images" switch is a MASTER over BOTH capture
/// gates. `togglingScreenshotMaster()` is the pure decision behind it, so the truth table and the
/// security invariant are pinned here without an AppDelegate. If ANY capture is on, turning the
/// master off clears both gates; if both are off, the master turns only the permissionless
/// clipboard-image path on. It must NEVER arm folder-watch, which needs its own folder grant.
final class AppSettingsScreenshotMasterTests: XCTestCase {

    private func settings(images: Bool, folderWatch: Bool) -> AppSettings {
        var s = AppSettings.default
        s.captureClipboardImages = images
        s.screenshotAutoCaptureEnabled = folderWatch
        return s
    }

    // 1: both on -> both off (the master is the single off switch for all capture).
    func testBothOnTurnsBothOff() {
        let result = settings(images: true, folderWatch: true).togglingScreenshotMaster()
        XCTAssertFalse(result.captureClipboardImages)
        XCTAssertFalse(result.screenshotAutoCaptureEnabled)
    }

    // 2: only clipboard images on -> both off (any-on collapses to off).
    func testImagesOnlyTurnsBothOff() {
        let result = settings(images: true, folderWatch: false).togglingScreenshotMaster()
        XCTAssertFalse(result.captureClipboardImages)
        XCTAssertFalse(result.screenshotAutoCaptureEnabled)
    }

    // 3: only folder-watch on -> both off (any-on collapses to off).
    func testFolderWatchOnlyTurnsBothOff() {
        let result = settings(images: false, folderWatch: true).togglingScreenshotMaster()
        XCTAssertFalse(result.captureClipboardImages)
        XCTAssertFalse(result.screenshotAutoCaptureEnabled)
    }

    // 4: both off -> only the permissionless clipboard-image path comes on, folder-watch stays off.
    func testBothOffEnablesOnlyClipboardImages() {
        let result = settings(images: false, folderWatch: false).togglingScreenshotMaster()
        XCTAssertTrue(result.captureClipboardImages)
        XCTAssertFalse(result.screenshotAutoCaptureEnabled)
    }

    // SECURITY INVARIANT: for EVERY starting state, the result never arms folder-watch. The popover
    // master can only ever enable the permissionless clipboard-image path; folder-watch needs an
    // explicit folder grant in Settings, so the master must leave it off in all four cases.
    func testNeverArmsFolderWatchFromAnyState() {
        for images in [false, true] {
            for folderWatch in [false, true] {
                let result = settings(images: images, folderWatch: folderWatch).togglingScreenshotMaster()
                XCTAssertFalse(result.screenshotAutoCaptureEnabled,
                               "master toggle armed folder-watch from (images: \(images), folderWatch: \(folderWatch))")
            }
        }
    }

    // The decision touches only the two capture gates; every other field is left untouched.
    func testLeavesUnrelatedFieldsUnchanged() {
        let before = settings(images: true, folderWatch: false)
        var expected = before
        expected.captureClipboardImages = false
        expected.screenshotAutoCaptureEnabled = false
        XCTAssertEqual(before.togglingScreenshotMaster(), expected)
    }
}
