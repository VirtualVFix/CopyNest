// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import CopyNestCore
@testable import CopyNestUI

/// ui-14: the shared settings-facing category labels + the "disabled when master off" predicate
/// used by the General-tab animation checklist, the Security-tab TTL list, and the Sync-tab list.
final class CaptureAnimationCategoryListTests: XCTestCase {

    // 17: every PrimaryType maps to a non-empty label; spot-check the wording that the raw value
    // would render wrong ("Personalinfo") or terse ("link").
    func testSettingsLabelForEveryPrimaryType() {
        for type in PrimaryType.allCases {
            XCTAssertFalse(CaptureAnimationCategoryList.settingsLabel(for: type).isEmpty,
                           "\(type) must have a settings label")
        }
        XCTAssertEqual(CaptureAnimationCategoryList.settingsLabel(for: .credential), "Credentials")
        XCTAssertEqual(CaptureAnimationCategoryList.settingsLabel(for: .personalInfo), "Personal Info")
        XCTAssertEqual(CaptureAnimationCategoryList.settingsLabel(for: .link), "Links")
    }

    // The checklist covers every category that can be the committed type, so the model and UI
    // can't drift (a pulse the user can't mute).
    func testCategoriesCoverEveryPrimaryType() {
        XCTAssertEqual(Set(CaptureAnimationCategoryList.categories), Set(PrimaryType.allCases))
    }

    // 18: the per-category controls are enabled only while the master animation is on.
    func testCategoryControlsDisabledWhenMasterOff() {
        var on = AppSettings.default
        on.captureAnimationEnabled = true
        XCTAssertTrue(CaptureAnimationCategoryList.controlsEnabled(on),
                      "the checklist is interactive while the master is on")

        var off = AppSettings.default
        off.captureAnimationEnabled = false
        XCTAssertFalse(CaptureAnimationCategoryList.controlsEnabled(off),
                       "the checklist is greyed while the master is off")
    }
}
#endif
