// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// ui-14: the pure `shouldAnimateCapture(for:)` pulse gate. The master toggle ANDs with the
/// per-category set, so master-off silences every category and a muted category stops its own
/// pulse only. Pure, so the menu-bar pulse decision is pinned here without a status item.
final class AppSettingsCaptureAnimationTests: XCTestCase {

    private func settings(master: Bool, categories: Set<PrimaryType>) -> AppSettings {
        var s = AppSettings.default
        s.captureAnimationEnabled = master
        s.captureAnimationCategories = categories
        return s
    }

    // 1 (SECURITY): master off -> NO pulse for any category, even with the full set. The master
    // is the single authoritative off switch.
    func testShouldAnimateCaptureMasterOffNeverPulsesForAnyCategory() {
        let s = settings(master: false, categories: Set(PrimaryType.allCases))
        for category in PrimaryType.allCases {
            XCTAssertFalse(s.shouldAnimateCapture(for: category),
                           "master off must silence \(category) regardless of the set")
        }
    }

    // 2 (SECURITY): master on, .credential muted -> copying a password does not announce itself,
    // while a still-animated category (.text) does.
    func testShouldAnimateCaptureCredentialMutedDoesNotPulse() {
        var categories = Set(PrimaryType.allCases)
        categories.remove(.credential)
        let s = settings(master: true, categories: categories)
        XCTAssertFalse(s.shouldAnimateCapture(for: .credential),
                       "a muted credential must not pulse the icon")
        XCTAssertTrue(s.shouldAnimateCapture(for: .text),
                      "a category still in the set keeps pulsing")
    }

    // 7: master on + category in the set -> pulse, for each PrimaryType.
    func testShouldAnimateCaptureMasterOnEnabledCategoryPulses() {
        let s = settings(master: true, categories: Set(PrimaryType.allCases))
        for category in PrimaryType.allCases {
            XCTAssertTrue(s.shouldAnimateCapture(for: category),
                          "master on + \(category) enabled must pulse")
        }
    }

    // 8: master on, one category removed -> that one false, the rest true, looped over all nine.
    func testShouldAnimateCaptureMutedCategoryNoPulsePerType() {
        for muted in PrimaryType.allCases {
            var categories = Set(PrimaryType.allCases)
            categories.remove(muted)
            let s = settings(master: true, categories: categories)
            XCTAssertFalse(s.shouldAnimateCapture(for: muted), "\(muted) muted must not pulse")
            for other in PrimaryType.allCases where other != muted {
                XCTAssertTrue(s.shouldAnimateCapture(for: other),
                              "muting \(muted) must not silence \(other)")
            }
        }
    }

    // 9: the default animates every category (the master-on, all-on baseline = today's behavior).
    func testDefaultAnimatesEveryCategory() {
        XCTAssertEqual(AppSettings.default.captureAnimationCategories, Set(PrimaryType.allCases))
        for category in PrimaryType.allCases {
            XCTAssertTrue(AppSettings.default.shouldAnimateCapture(for: category),
                          "the default pulses for \(category)")
        }
    }
}
