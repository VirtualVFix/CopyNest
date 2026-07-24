// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// fix-17: `SettingsResetNotice.mapping` is the pure decision `AppDelegate.bootstrap()` calls into
/// (the red step left this seam unpinned -- it can't be unit-tested through the app). Covers the
/// "one notice, not N; nothing on a clean or cosmetic-only load; no value in the message" contract.
final class SettingsResetNoticeTests: XCTestCase {
    func testEmptyReportMapsToNil() {
        XCTAssertNil(SettingsResetNotice.mapping(for: SettingsFallbackReport()))
    }

    func testCosmeticOnlyFallbackMapsToNil() {
        let report = SettingsFallbackReport(fields: ["rowDensity"])
        XCTAssertNil(SettingsResetNotice.mapping(for: report),
                    "a purely cosmetic fallback (rowDensity) must not trigger the reset notice")
    }

    func testSecurityRelevantFallbackMapsToOneSettingsResetNotice() {
        let report = SettingsFallbackReport(fields: ["requireTouchIDOnOpen"])
        let mapping = SettingsResetNotice.mapping(for: report)
        XCTAssertEqual(mapping?.notice.kind, .settingsReset)
        XCTAssertEqual(mapping?.notice.count, 1, "exactly one notice, never one per fallen-back field")
    }

    // Metadata only: the log line names the FIELD (an identifier), never a settings VALUE. This is
    // a direct string check because `SettingsFallbackReport.fields` is structurally value-free
    // already (Set<String> of identifiers) -- the proof here is that the mapping doesn't invent a
    // way to smuggle a value in through the message.
    func testMessageNamesFieldsNotValues() {
        let report = SettingsFallbackReport(fields: ["requireTouchIDOnOpen", "categoryTTLs"])
        let mapping = SettingsResetNotice.mapping(for: report)
        XCTAssertNotNil(mapping)
        XCTAssertTrue(mapping!.logMessage.contains("requireTouchIDOnOpen"))
        XCTAssertTrue(mapping!.logMessage.contains("categoryTTLs"))
    }

    func testWholeBlobMapsToAFixedMessageNotTheSentinelToken() {
        let report = SettingsFallbackReport(fields: [SettingsFallbackReport.wholeBlob])
        let mapping = SettingsResetNotice.mapping(for: report)
        XCTAssertNotNil(mapping)
        XCTAssertFalse(mapping!.logMessage.contains(SettingsFallbackReport.wholeBlob),
                       "the whole-blob case gets a readable message, not the literal sentinel token")
    }

    // A whole-blob reset always warrants the notice: it flips every security field at once, so the
    // mapping must fire even though `wholeBlob` isn't a named field. Pairs with the message check above.
    func testWholeBlobReportFiresTheNotice() {
        let mapping = SettingsResetNotice.mapping(for: SettingsFallbackReport(fields: [SettingsFallbackReport.wholeBlob]))
        XCTAssertEqual(mapping?.notice.kind, .settingsReset)
        XCTAssertEqual(mapping?.notice.count, 1)
    }

    // A mixed report (one security field + one cosmetic field) still fires exactly one notice because
    // a security field is present, and the log names BOTH fields (sorted), never dropping the cosmetic
    // one from the metadata line just because it isn't what triggered the notice.
    func testMixedSecurityAndCosmeticReportFiresOnceAndNamesBoth() {
        let report = SettingsFallbackReport(fields: ["rowDensity", "requireTouchIDOnOpen"])
        let mapping = SettingsResetNotice.mapping(for: report)
        XCTAssertEqual(mapping?.notice.kind, .settingsReset)
        XCTAssertEqual(mapping?.notice.count, 1, "one notice, not one per fallen-back field")
        XCTAssertTrue(mapping!.logMessage.contains("requireTouchIDOnOpen"))
        XCTAssertTrue(mapping!.logMessage.contains("rowDensity"),
                      "the cosmetic field is still named in the metadata log line")
        // Field names are joined sorted, so the line is stable across the Set's iteration order.
        XCTAssertTrue(mapping!.logMessage.contains("requireTouchIDOnOpen, rowDensity"),
                      "fields are sorted in the log line for a deterministic message")
    }

    // The sub-field report forms (`categoryTTLs` for a corrupt map entry, `suppressedNotices.sanitized`
    // for a dropped kind) each fire via the prefix match, not an exact-name match. Pins that a
    // sanitize drop -- reported under a compound identifier -- still gates the notice on.
    func testSubFieldReportIdentifiersAreSecurityRelevant() {
        XCTAssertNotNil(SettingsResetNotice.mapping(for: SettingsFallbackReport(fields: ["suppressedNotices.sanitized"])),
                        "a sanitize drop is security-relevant even under a compound identifier")
        XCTAssertNotNil(SettingsResetNotice.mapping(for: SettingsFallbackReport(fields: ["categoryTTLs"])),
                        "a corrupt TTL entry gates the notice on")
        XCTAssertNotNil(SettingsResetNotice.mapping(for: SettingsFallbackReport(fields: ["watchedFolders"])),
                        "losing watchedFolders to decode corruption is security-relevant, matching how folder ACCESS loss is a permission notice")
    }
}
