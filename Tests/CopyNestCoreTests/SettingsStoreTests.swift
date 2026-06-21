// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

final class SettingsStoreTests: XCTestCase {
    /// Each test gets a throwaway UserDefaults domain so nothing touches the real app
    /// defaults or leaks between tests.
    private func makeStore() -> (SettingsStore, UserDefaults, String) {
        let suiteName = "test.copynest.settings.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = SettingsStore(defaults: defaults, key: "settings")
        // Capture only the Sendable suite name; clearing the domain by name on the
        // shared instance avoids sending the non-Sendable `defaults` into the block.
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        return (store, defaults, "settings")
    }

    func testLoadWithNoStoredDataReturnsDefault() {
        let (store, _, _) = makeStore()
        XCTAssertEqual(store.load(), .default)
    }

    func testSaveThenLoadRoundTrips() {
        let (store, _, _) = makeStore()
        var settings = AppSettings.default
        settings.maxItems = 999
        settings.launchAtLogin = true
        settings.autoPasteEnabled = false
        settings.deniedBundleIDs = ["com.example.app"]
        settings.watchedFolders = [WatchedFolder(displayName: "Shots", bookmarkData: Data([1, 2, 3, 4]))]

        store.save(settings)

        XCTAssertEqual(store.load(), settings)
    }

    func testSaveOverwritesPreviousValue() {
        let (store, _, _) = makeStore()
        var first = AppSettings.default
        first.maxItems = 100
        store.save(first)

        var second = AppSettings.default
        second.maxItems = 200
        store.save(second)

        XCTAssertEqual(store.load().maxItems, 200)
    }

    func testLoadWithCorruptDataReturnsDefault() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data("not json".utf8), forKey: key)

        // Must degrade, not crash or throw.
        XCTAssertEqual(store.load(), .default)
    }

    /// A blob written by an older build that lacks newer fields must decode field by
    /// field, taking defaults for anything absent. This is the back-compat contract
    /// every future settings field depends on, exercised through the store.
    func testLoadDecodesPartialJSONWithPerFieldDefaults() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"maxItems": 4242}"#.utf8), forKey: key)

        let loaded = store.load()
        XCTAssertEqual(loaded.maxItems, 4242)
        XCTAssertEqual(loaded.autoPasteEnabled, AppSettings.default.autoPasteEnabled)
        XCTAssertEqual(loaded.launchAtLogin, AppSettings.default.launchAtLogin)
        XCTAssertEqual(loaded.categoryTTLs, AppSettings.default.categoryTTLs)
    }

    // ui-01 view fields persist, and a blob written before they existed loads the
    // view defaults rather than nil/garbage.
    func testViewSettingsRoundTripAndBackCompat() {
        let (store, defaults, key) = makeStore()
        var s = AppSettings.default
        s.previewPaneEnabled = false
        s.rowDensity = .rich
        s.typeIndicator = .bar
        s.inlineActions = false
        s.quickStripMode = true
        s.pasteOnSelect = true
        store.save(s)
        XCTAssertEqual(store.load(), s)

        defaults.set(Data(#"{"maxItems": 25}"#.utf8), forKey: key)
        let loaded = store.load()
        XCTAssertTrue(loaded.previewPaneEnabled)
        XCTAssertEqual(loaded.rowDensity, .comfortable)
        XCTAssertEqual(loaded.typeIndicator, .chip)
        XCTAssertTrue(loaded.inlineActions)
        XCTAssertFalse(loaded.quickStripMode)
        XCTAssertFalse(loaded.pasteOnSelect)
    }

    // feature-09: the OCR opt-in persists when true, and a blob written before the field
    // existed loads the consent-first default (false) via the decodeIfPresent ?? fallback
    // pattern. A settings field that defaulted to true on absence would silently enable
    // OCR on upgrade, which the concealed-by-default policy forbids.
    func testOCRSettingRoundTripAndBackCompat() {
        let (store, defaults, key) = makeStore()
        var s = AppSettings.default
        s.ocrImageText = true
        store.save(s)
        XCTAssertTrue(store.load().ocrImageText, "ocrImageText round-trips when enabled")

        defaults.set(Data(#"{"maxItems": 25}"#.utf8), forKey: key)
        let loaded = store.load()
        XCTAssertFalse(loaded.ocrImageText, "a pre-feature-09 blob loads OCR off (consent-first default)")
        XCTAssertEqual(loaded.ocrImageText, AppSettings.default.ocrImageText)
    }

    // The clipboard image/screenshot capture toggle round-trips, and (unlike the OCR opt-in)
    // a pre-feature blob loads it ON. Capture is a core use case, so the field is opt-OUT: a
    // false default on absence would silently stop capturing screenshots on upgrade.
    func testCaptureClipboardImagesRoundTripAndBackCompatDefaultsOn() {
        let (store, defaults, key) = makeStore()
        var s = AppSettings.default
        s.captureClipboardImages = false
        store.save(s)
        XCTAssertFalse(store.load().captureClipboardImages, "the off choice round-trips")

        defaults.set(Data(#"{"maxItems": 25}"#.utf8), forKey: key)
        XCTAssertTrue(store.load().captureClipboardImages,
                      "a pre-feature blob loads capture ON (opt-out default), not off")
    }

    // ui-12: muted advisory kinds persist, and a pre-feature blob loads an empty set (nothing
    // muted), so an upgrade never silently hides a notice the user never dismissed.
    func testSuppressedNoticesRoundTripAndBackCompatEmpty() {
        let (store, defaults, key) = makeStore()
        var s = AppSettings.default
        s.suppressedNotices = [NoticeKind.oversizedImageSkipped.rawValue]
        store.save(s)
        XCTAssertEqual(store.load().suppressedNotices, [NoticeKind.oversizedImageSkipped.rawValue])

        defaults.set(Data(#"{"maxItems": 25}"#.utf8), forKey: key)
        XCTAssertEqual(store.load().suppressedNotices, [], "a pre-feature blob loads nothing muted")
    }

    // These rawValues land in persisted JSON, so reordering or renaming a case would
    // silently break old blobs. Pin them.
    func testViewEnumRawValuesAreStable() {
        XCTAssertEqual(RowDensity.allCases.map(\.rawValue), ["compact", "comfortable", "rich"])
        XCTAssertEqual(TypeIndicator.allCases.map(\.rawValue), ["chip", "bar"])
    }
}
