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

    // fix-17: the silent-reset contract flips. An unparseable blob still degrades to `.default`
    // (never crash/throw), but the reset is no longer INVISIBLE: `loadReporting()` surfaces a
    // metadata-only fallback report naming the whole blob, which the app maps to one advisory
    // "settings reset" notice + a metadata-only log line. (Was: pinned the silent reset as intended.)
    func testLoadWithCorruptDataDegradesToDefaultAndReportsReset() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data("not json".utf8), forKey: key)

        // Back-compat: the non-reporting load() still returns .default (existing call sites keep working).
        XCTAssertEqual(store.load(), .default, "must degrade, not crash or throw")

        // The new seam makes the reset visible instead of silent.
        let result = store.loadReporting()
        XCTAssertEqual(result.settings, .default)
        XCTAssertFalse(result.report.isEmpty, "the reset must be reported, not silent")
        XCTAssertTrue(result.report.fields.contains(SettingsFallbackReport.wholeBlob),
                      "an unparseable blob reports the whole blob, not a single field")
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

    // ui-14, test 10: a subset of animated categories round-trips through the store.
    func testCaptureAnimationCategoriesRoundTrip() {
        let (store, _, _) = makeStore()
        var s = AppSettings.default
        s.captureAnimationCategories.remove(.credential)
        s.captureAnimationCategories.remove(.personalInfo)
        store.save(s)
        XCTAssertEqual(store.load().captureAnimationCategories, s.captureAnimationCategories)
        XCTAssertFalse(store.load().captureAnimationCategories.contains(.credential))
    }

    // ui-14, test 6 (SECURITY/back-compat): a pre-feature blob (no captureAnimationCategories key)
    // loads with EVERY category animating, so an upgrade keeps pulsing for everything, byte-for-byte
    // today's master-on behavior. A field that defaulted to empty on absence would silently stop
    // pulsing for an existing user.
    func testCaptureAnimationCategoriesBackCompatLoadsAllOn() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"maxItems": 25}"#.utf8), forKey: key)
        XCTAssertEqual(store.load().captureAnimationCategories, Set(PrimaryType.allCases),
                       "a pre-feature blob loads every category animating (no silent behavior change)")
    }

    // Bug A / consent-first: a fresh install must NOT watch any folder, so launch never probes a
    // TCC-protected directory (~/Desktop) and never trips a folder permission prompt. Folder-watch
    // is opt-in (like launch-at-login): the user enables it and picks the folder in Settings ▸
    // Capture. Clipboard image capture stays opt-out (no permission needed); animation stays on.
    func testFreshDefaultHasFolderWatchOff() {
        let d = AppSettings.default
        XCTAssertFalse(d.screenshotAutoCaptureEnabled, "folder-watch is opt-in; a fresh install watches nothing")
        XCTAssertTrue(d.watchedFolders.isEmpty, "no seeded folder, so launch probes nothing")
        XCTAssertTrue(d.captureAnimationEnabled)
        XCTAssertTrue(d.captureClipboardImages, "clipboard image capture stays opt-out (no permission needed)")
    }

    // Upgrade safety: an existing blob that predates the screenshot fields must NOT have
    // folder-watch silently switched on, even though fresh installs default it on. The capture
    // animation, harmless to default on, follows `.default`.
    func testOldBlobKeepsScreenshotOffButAnimationOn() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"maxItems": 25}"#.utf8), forKey: key)
        let loaded = store.load()
        XCTAssertFalse(loaded.screenshotAutoCaptureEnabled, "upgrade must not silently enable folder-watch")
        XCTAssertTrue(loaded.watchedFolders.isEmpty)
        XCTAssertTrue(loaded.captureAnimationEnabled, "a pre-feature blob defaults the animation on")
    }

    func testDefaultDesktopIsUngrantedSeedEntry() {
        let desktop = WatchedFolder.defaultDesktop
        XCTAssertTrue(desktop.isDefault)
        XCTAssertNil(desktop.bookmarkData)
        XCTAssertEqual(desktop.displayName, "Desktop")
    }

    // A legacy WatchedFolder blob (non-optional bookmarkData, no isDefault key) still decodes:
    // bookmarkData carries through and isDefault defaults to false.
    func testWatchedFolderDecodesLegacyBlobWithoutIsDefault() throws {
        let json = #"{"id":"11111111-1111-1111-1111-111111111111","displayName":"Old Shots","bookmarkData":"AQIDBA=="}"#
        let folder = try JSONDecoder().decode(WatchedFolder.self, from: Data(json.utf8))
        XCTAssertFalse(folder.isDefault, "a legacy folder blob without isDefault defaults to false")
        XCTAssertEqual(folder.bookmarkData, Data([1, 2, 3, 4]))
        XCTAssertEqual(folder.displayName, "Old Shots")
    }

    // These rawValues land in persisted JSON, so reordering or renaming a case would
    // silently break old blobs. Pin them.
    func testViewEnumRawValuesAreStable() {
        XCTAssertEqual(RowDensity.allCases.map(\.rawValue), ["compact", "comfortable", "rich"])
        XCTAssertEqual(TypeIndicator.allCases.map(\.rawValue), ["chip", "bar", "none"])
    }
}
