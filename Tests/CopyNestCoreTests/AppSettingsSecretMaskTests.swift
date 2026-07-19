// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-17: `secretMaskStyle` and `showRealSecretSize` are both conservative-by-default,
/// opt-in disclosures (CLAUDE.md §6). An older blob missing either key decodes to the default
/// (hideAll / off) via the standard `decodeIfPresent ?? fallback` pattern. `secretMaskStyle`
/// additionally uses a DELIBERATE deviation from that pattern (Decision 4): `(try?
/// c.decode(SecretMaskStyle.self, forKey:)) ?? .hideAll`, so an unknown raw value from a future
/// blob (a downgrade scenario) degrades to the conservative default for JUST that key, instead of
/// throwing the whole settings decode away and resetting every other security setting.
final class AppSettingsSecretMaskTests: XCTestCase {

    // MARK: - Defaults

    func testDefaultStyleIsHideAll() {
        XCTAssertEqual(AppSettings.default.secretMaskStyle, .hideAll)
    }

    func testDefaultRealSecretSizeIsOff() {
        XCTAssertFalse(AppSettings.default.showRealSecretSize)
    }

    // MARK: - Older blob decodes to defaults

    func testOlderBlobMissingBothKeysDecodesToDefaults() throws {
        let blob = Data(#"{"maxItems": 25}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.secretMaskStyle, .hideAll, "an older blob decodes to the conservative default style")
        XCTAssertFalse(decoded.showRealSecretSize, "an older blob decodes to real-size OFF")
    }

    // MARK: - Round trip

    func testInRangeValuesRoundTrip() throws {
        var settings = AppSettings.default
        settings.secretMaskStyle = .showEnds
        settings.showRealSecretSize = true
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.secretMaskStyle, .showEnds, "a chosen style persists across a round-trip")
        XCTAssertTrue(decoded.showRealSecretSize, "the real-size opt-in persists across a round-trip")
    }

    func testEveryStyleRoundTrips() throws {
        for style in SecretMaskStyle.allCases {
            var settings = AppSettings.default
            settings.secretMaskStyle = style
            let data = try JSONEncoder().encode(settings)
            let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
            XCTAssertEqual(decoded.secretMaskStyle, style)
        }
    }

    // MARK: - The deliberate deviation: an unknown raw value degrades to .hideAll, not a thrown decode

    func testUnknownStyleRawValueDegradesToHideAllWithoutFailingTheWholeDecode() throws {
        let blob = Data(#"{"secretMaskStyle": "showAllOfIt", "maxItems": 500}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.secretMaskStyle, .hideAll,
                       "an unknown future raw value must degrade to the conservative default")
        XCTAssertEqual(decoded.maxItems, 500,
                       "the unknown enum value must not throw away the rest of the settings blob")
    }
}
