// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-17: `secretMaskStyle` is a conservative-by-default, opt-in disclosure (CLAUDE.md §6).
/// An older blob missing the key decodes to the default (hideAll) via the standard
/// `decodeIfPresent ?? fallback` pattern. It additionally uses a DELIBERATE deviation from that
/// pattern (Decision 4): `(try? c.decode(SecretMaskStyle.self, forKey:)) ?? .hideAll`, so an
/// unknown raw value from a future blob (a downgrade scenario) degrades to the conservative
/// default for JUST that key, instead of throwing the whole settings decode away and resetting
/// every other security setting.
final class AppSettingsSecretMaskTests: XCTestCase {

    // MARK: - Defaults

    func testDefaultStyleIsHideAll() {
        XCTAssertEqual(AppSettings.default.secretMaskStyle, .hideAll)
    }

    // MARK: - Older blob decodes to defaults

    func testOlderBlobMissingBothKeysDecodesToDefaults() throws {
        let blob = Data(#"{"maxItems": 25}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.secretMaskStyle, .hideAll, "an older blob decodes to the conservative default style")
    }

    // MARK: - Round trip

    func testInRangeValuesRoundTrip() throws {
        var settings = AppSettings.default
        settings.secretMaskStyle = .showEnds
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertEqual(decoded.secretMaskStyle, .showEnds, "a chosen style persists across a round-trip")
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

    // MARK: - fix-25: an older blob that still carries "showRealSecretSize" decodes cleanly
    //
    // Durability pin (green today AND after fix-25 removes the property): a persisted settings blob
    // written by a build that still had the toggle must keep decoding once the key is gone. Codable
    // ignores an unknown key, so the stale "showRealSecretSize" is dropped and every other field
    // survives. This never references the Swift property, so it COMPILES unchanged across the
    // removal. Legitimately already-green: it pins a back-compat guarantee fix-25 must not break,
    // not a behavior change (the disclosure-removal proof lives in the render-shim RED companions
    // and the field-count tripwire).
    func testFix25StaleShowRealSecretSizeKeyDecodesAndOtherFieldsSurvive() throws {
        let blob = Data(#"{"showRealSecretSize": true, "maxItems": 500, "secretMaskStyle": "showEnds", "maskWhileRecording": true}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertEqual(decoded.maxItems, 500, "a stale showRealSecretSize key must not throw away the rest of the blob")
        XCTAssertEqual(decoded.secretMaskStyle, .showEnds, "the mask style still decodes alongside the stale key")
        XCTAssertTrue(decoded.maskWhileRecording, "the recording-mask setting still decodes alongside the stale key")
    }

    // Full-breadth version of the pin above: a complete old-format blob (EVERY field set to a
    // non-default value, plus the stale "showRealSecretSize": true a pre-fix-25 build wrote) must
    // decode with every surviving field intact -- not just the four the sample above spot-checks.
    // Built by encoding a fully-non-default AppSettings through the app's OWN serializer, then
    // splicing the stale key into the JSON object, so all 32 fields are exercised exactly as the
    // app persists them (dictionaries, sets, nested WatchedFolder), and the whole thing must
    // round-trip back to an EQUAL value. Guards the fix-25 back-compat promise across the full
    // struct, and would trip if a future edit made a stale key throw the decode.
    func testFix25FullOldFormatBlobWithStaleKeyDecodesEveryFieldIntact() throws {
        var original = AppSettings.default
        original.maxItems = 500
        original.maxImageBytes = 5 * 1024 * 1024
        original.maxInlineTextBytes = 2 * 1024 * 1024
        original.autoPasteEnabled = false
        original.requireTouchIDOnOpen = true
        original.requireTouchIDForCredentials = false
        original.maskWhileRecording = false
        original.idleLockSeconds = 99
        original.categoryTTLs[.credential] = .seconds(30)
        original.deniedBundleIDs.insert("com.example.app")
        original.syncEnabled = true
        original.syncedCategories.insert(.other)
        original.pollingIdleHz = 2.0
        original.pollingBoostHz = 8.0
        original.pollingBoostSeconds = 10.0
        original.screenshotAutoCaptureEnabled = true
        original.watchedFolders.append(WatchedFolder(displayName: "Inbox", bookmarkData: nil))
        original.captureClipboardImages = false
        original.launchAtLogin = true
        original.previewPaneEnabled = false
        original.rowDensity = .compact
        original.typeIndicator = .bar
        original.inlineActions = false
        original.quickStripMode = true
        original.pasteOnSelect = true
        original.captureAnimationEnabled = false
        original.captureAnimationCategories.remove(.text)
        original.ocrImageText = true
        original.suppressedNotices.insert(NoticeKind.oversizedImageSkipped.rawValue)
        original.showUpdateNotesOnLaunch = false
        original.menuRecentItemCount = 12   // in range 0...25 so the decode clamp is a no-op
        original.secretMaskStyle = .showEnds

        // Splice the stale key into the app's own encoded blob, mimicking a settings file a build
        // that still had the toggle would have written.
        let encoded = try JSONEncoder().encode(original)
        var object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        XCTAssertNil(object["showRealSecretSize"], "the current encoder must not emit the removed key")
        object["showRealSecretSize"] = true
        let oldFormatBlob = try JSONSerialization.data(withJSONObject: object)

        let decoded = try JSONDecoder().decode(AppSettings.self, from: oldFormatBlob)
        XCTAssertEqual(decoded, original,
                       "every surviving field must round-trip intact; the stale showRealSecretSize key is ignored")
    }
}
