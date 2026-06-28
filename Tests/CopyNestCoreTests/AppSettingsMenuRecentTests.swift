// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// `menuRecentItemCount` is the user setting (General ▸ Menu bar) for how many recent clips the
/// menu-bar popover lists. It defaults to 5, an older blob missing the key decodes to 5 via the
/// `decodeIfPresent ?? fallback` back-compat pattern, and any value is clamped to 0...25 on load
/// (0 hides the list, 25 is the floor of `maxItems`) so a hand-edited or future blob can't drive
/// an out-of-range history read.
final class AppSettingsMenuRecentTests: XCTestCase {

    func testDefaultIsFive() {
        XCTAssertEqual(AppSettings.default.menuRecentItemCount, 5)
    }

    /// A blob predating this field decodes to the default 5, not 0/garbage.
    func testOlderBlobDecodesToDefault() throws {
        let blob = Data(#"{"maxItems": 25}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.menuRecentItemCount, 5,
                       "an older settings blob missing the key must decode to the default (5)")
    }

    /// An in-range value round-trips, proving it persists rather than always falling back.
    func testInRangeValueRoundTrips() throws {
        var settings = AppSettings.default
        settings.menuRecentItemCount = 12
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.menuRecentItemCount, 12, "an in-range choice persists across a round-trip")
    }

    /// Out-of-range blobs are pulled back into 0...25 on decode, not trusted verbatim.
    func testDecodeClampsAboveMax() throws {
        let blob = Data(#"{"menuRecentItemCount": 99}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.menuRecentItemCount, 25, "above-range clamps to 25")
    }

    func testDecodeClampsBelowZero() throws {
        let blob = Data(#"{"menuRecentItemCount": -3}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.menuRecentItemCount, 0, "below-range clamps to 0")
    }

    /// Zero is a valid choice (hide the menu's recent list), not clamped up to 1.
    func testZeroIsAllowed() throws {
        let blob = Data(#"{"menuRecentItemCount": 0}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.menuRecentItemCount, 0, "0 is a valid value: it hides the recent list")
    }
}
