// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// fix-17: TTL and settings-decode resilience. Three retention/integrity defects (2026-07-04
/// audit, storage findings 3/4/7):
///   1. a categoryTTLs map missing a category key silently means keep-forever (CLAUDE.md §6 says
///      "absence is never an implicit keep-forever");
///   2. one corrupt field throws the whole blob away and silently resets every security setting;
///   3. capture hardcodes 60s for a credential while Move-to-Secure honors categoryTTLs[.credential].
///
/// Phase 1 here are behavioral reds that COMPILE and RUN against current code and fail on their
/// assertion (the decode already exists; the resilient behavior does not). The Phase 2 reds that
/// need the new (settings, fallback report) seam live below the marker and are compile-reds until
/// the green step lands that API.
final class SettingsResilienceTests: XCTestCase {

    // MARK: - Fixtures (fixed JSON literals; no randomness, no wall clock)

    /// A real pre-`.personalInfo`-era blob shape: the eight categories that existed BEFORE
    /// `.personalInfo` was added, each with its default TTL, and NO `personalInfo` pair. Encoded
    /// exactly as `JSONEncoder` serializes `[PrimaryType: TTLOption]` (an array of alternating
    /// String-key / TTLOption-object pairs). An older build wrote precisely this.
    private static let prePersonalInfoBlob = #"""
    {"maxItems":25,"categoryTTLs":["text",{"days":{"_0":7}},"link",{"days":{"_0":30}},"image",{"hours":{"_0":24}},"code",{"days":{"_0":7}},"credential",{"seconds":{"_0":60}},"color",{"forever":{}},"file",{"days":{"_0":30}},"other",{"days":{"_0":7}}]}
    """#

    /// Valid JSON where ONLY `rowDensity` carries an unknown enum raw value ("ultrawide" is not a
    /// `RowDensity` case). Every other field is well-formed and non-default, so a per-field-tolerant
    /// decode must keep them and fall back only `rowDensity`. Today `decodeIfPresent(RowDensity)`
    /// throws on the present-but-invalid value, so the whole decode throws and load() returns
    /// `.default`, discarding the security fields below.
    private static let oneBadEnumBlob = #"""
    {"maxItems":4242,"requireTouchIDOnOpen":true,"autoPasteEnabled":false,"rowDensity":"ultrawide"}
    """#

    /// A persisted `suppressedNotices` set that contains a NEVER-suppressible (action-needed) kind
    /// alongside a legitimate advisory one. The decode must drop the non-suppressible kind
    /// (write-side close of NoticeDecision's read-side defense) and keep the advisory.
    private static let pollutedSuppressedNoticesBlob = #"""
    {"maxItems":25,"suppressedNotices":["clipboardCaptureFailed","oversizedImageSkipped"]}
    """#

    private func makeStore() -> (SettingsStore, UserDefaults, String) {
        let suiteName = "test.copynest.fix17.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = SettingsStore(defaults: defaults, key: "settings")
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        return (store, defaults, "settings")
    }

    // MARK: - Phase 1: behavioral reds (run today, fail on assertion)

    /// SECURITY PIN (CLAUDE.md §6 auto-expiry, conservative retention): a category key absent from a
    /// decoded `categoryTTLs` map must be backfilled from `AppSettings.default`, never left nil.
    /// A nil entry makes `categoryTTLs[.personalInfo]?.ttl()` return nil == keep-forever, so a blob
    /// written before `.personalInfo` existed would retain PII forever while `.default` says 7 days.
    /// RED today: decode does no per-key backfill, so the key stays nil.
    func testPrePersonalInfoBlobBackfillsCategoryTTLToDefault() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(Self.prePersonalInfoBlob.utf8), forKey: key)

        let loaded = store.load()
        XCTAssertEqual(loaded.categoryTTLs[.personalInfo], .days(7),
                       "a missing category key must backfill to the 7-day default, not keep-forever")
        // Backfill must not clobber the keys the blob DID carry.
        XCTAssertEqual(loaded.categoryTTLs[.text], .days(7))
        XCTAssertEqual(loaded.categoryTTLs[.credential], .seconds(60))
        XCTAssertEqual(loaded.categoryTTLs[.color], .forever)
    }

    /// SECURITY PIN (CLAUDE.md §6): one corrupt field must not silently reset every OTHER field to
    /// `.default`. A blob with a valid `maxItems`, `requireTouchIDOnOpen`, and `autoPasteEnabled`
    /// plus a single unknown `rowDensity` value must keep those three and fall back only rowDensity.
    /// RED today: the unknown enum throws the whole decode, so load() returns `.default` and the
    /// security fields silently flip (Touch-ID off, auto-paste on).
    func testOneBadEnumValueKeepsEveryOtherField() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(Self.oneBadEnumBlob.utf8), forKey: key)

        let loaded = store.load()
        XCTAssertEqual(loaded.maxItems, 4242, "a valid field must survive a sibling's corruption")
        XCTAssertTrue(loaded.requireTouchIDOnOpen,
                      "a corrupt sibling must not silently turn OFF a security gate")
        XCTAssertFalse(loaded.autoPasteEnabled,
                       "a corrupt sibling must not silently turn ON auto-paste")
        XCTAssertEqual(loaded.rowDensity, .comfortable,
                       "only the corrupt field falls back to its default")
    }

    /// SECURITY PIN (CLAUDE.md §6 notice-suppression invariant): a persisted `suppressedNotices`
    /// containing a never-suppressible (action-needed) kind must have that kind dropped at decode.
    /// This is the write-side close of NoticeDecision.shouldPresent's read-side defense: a muted
    /// permission notice would silently disable a capability the user turned on. RED today: the set
    /// decodes verbatim, so the non-suppressible kind survives.
    func testDecodeDropsNonSuppressibleKindFromSuppressedNotices() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(Self.pollutedSuppressedNoticesBlob.utf8), forKey: key)

        let loaded = store.load()
        XCTAssertFalse(loaded.suppressedNotices.contains(NoticeKind.clipboardCaptureFailed.rawValue),
                       "a never-suppressible kind must be sanitized out of suppressedNotices on decode")
        XCTAssertTrue(loaded.suppressedNotices.contains(NoticeKind.oversizedImageSkipped.rawValue),
                      "a legitimately-suppressible advisory kind must be kept")
    }

    /// The case that proves the sanitize keys off `isSuppressible`, not off `severity == .permission`:
    /// `secureEnclaveFallback` (fix-21 C2) has ADVISORY severity but is non-suppressible. A sanitize
    /// keyed on severity would WRONGLY keep it; keying on `isSuppressible` drops it. A standing at-rest
    /// key downgrade must never be muteable, so it must not survive in `suppressedNotices` even when the
    /// blob decoded cleanly. The drop is also reported.
    func testDecodeDropsSecureEnclaveFallbackAdvisoryButNonSuppressibleAndReports() {
        // Guard the premise the whole test rests on: advisory severity, but non-suppressible.
        XCTAssertEqual(NoticeKind.secureEnclaveFallback.severity, .advisory)
        XCTAssertFalse(NoticeKind.secureEnclaveFallback.isSuppressible)

        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"suppressedNotices":["secureEnclaveFallback","oversizedImageSkipped"]}"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertFalse(result.settings.suppressedNotices.contains(NoticeKind.secureEnclaveFallback.rawValue),
                       "an advisory-severity BUT non-suppressible kind must be sanitized out (keys off isSuppressible, not severity)")
        XCTAssertTrue(result.settings.suppressedNotices.contains(NoticeKind.oversizedImageSkipped.rawValue),
                      "a genuinely suppressible advisory is kept")
        XCTAssertTrue(result.report.fields.contains("suppressedNotices.sanitized"),
                      "dropping a non-suppressible kind is a reported sanitize event")
    }

    // MARK: - Phase 2: the (settings, fallback report) seam (compile-reds until green lands the API)
    //
    // The new seam `SettingsStore.loadReporting() -> SettingsLoadResult` returns the decoded
    // settings AND a `SettingsFallbackReport`. The report is METADATA ONLY, mirroring fix-26's
    // Bool-only LaunchFragmentSweepOutcome: it carries fallen-back FIELD IDENTIFIERS
    // (`report.fields: Set<String>`), never a settings value and never clipboard-adjacent content,
    // so a value structurally cannot reach a log or notice. `SettingsFallbackReport.wholeBlob` is
    // the distinguished identifier for "the entire blob was unparseable" (tier a), as opposed to a
    // named field (tier b). `report.hasSecurityRelevantFallback` is the gate the app maps to ONE
    // advisory "settings reset" notice + a metadata-only log line.

    /// A clean, fully-formed blob reports NOTHING: empty report, and (app contract) no notice, no
    /// log. Round-trips `.default` through save/loadReporting.
    func testLoadReportingCleanBlobHasEmptyReport() {
        let (store, _, _) = makeStore()
        store.save(.default)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings, .default)
        XCTAssertTrue(result.report.isEmpty, "a clean load must produce no fallback report")
        XCTAssertFalse(result.report.hasSecurityRelevantFallback)
    }

    /// Tier (a): an unparseable blob degrades to `.default` AND reports the WHOLE blob (not a single
    /// field). This is the fix-17 flip of the old silent-reset contract.
    func testLoadReportingUnparseableBlobReportsWholeBlob() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data("not json".utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings, .default, "an unparseable blob still degrades to .default")
        XCTAssertFalse(result.report.isEmpty)
        XCTAssertTrue(result.report.fields.contains(SettingsFallbackReport.wholeBlob),
                      "tier (a) reports the whole blob, not a single field")
        XCTAssertTrue(result.report.hasSecurityRelevantFallback,
                      "a whole-blob reset flips security settings, so it is security-relevant")
    }

    /// Tier (b): one bad field (unknown `rowDensity`) is reported by NAME while every other field
    /// keeps its decoded value. rowDensity is cosmetic, so this fallback alone is NOT
    /// security-relevant (no reset notice for a purely cosmetic corruption).
    func testLoadReportingOneBadFieldNamesItAndKeepsSiblings() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(Self.oneBadEnumBlob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.maxItems, 4242, "siblings of the bad field survive")
        XCTAssertTrue(result.settings.requireTouchIDOnOpen)
        XCTAssertEqual(result.settings.rowDensity, .comfortable, "only rowDensity falls back")
        XCTAssertTrue(result.report.fields.contains("rowDensity"), "the fallen-back field is named")
        XCTAssertFalse(result.report.fields.contains(SettingsFallbackReport.wholeBlob),
                       "tier (b) is a single-field fallback, not a whole-blob reset")
        XCTAssertFalse(result.report.hasSecurityRelevantFallback,
                       "a cosmetic-only fallback (rowDensity) does not warrant the reset notice")
    }

    /// A wrong-TYPE value on a security field (auth gate) is a tier-(b) fallback that IS
    /// security-relevant, so the report gates the advisory notice on.
    func testLoadReportingSecurityFieldFallbackIsSecurityRelevant() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"maxItems":25,"requireTouchIDOnOpen":"nope"}"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.requireTouchIDOnOpen, AppSettings.default.requireTouchIDOnOpen,
                       "a corrupt auth gate falls back to its default value")
        XCTAssertTrue(result.report.fields.contains("requireTouchIDOnOpen"))
        XCTAssertTrue(result.report.hasSecurityRelevantFallback,
                      "an auth-gate fallback warrants the advisory reset notice")
    }

    /// A MISSING category key is a normal upgrade path (pre-`.personalInfo` blobs are the norm), so
    /// its backfill is NOT a reported fallback event: the report stays empty even though the value
    /// was filled in. Contrast the corrupt-value case below.
    func testLoadReportingMissingCategoryKeyIsNotAFallbackEvent() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(Self.prePersonalInfoBlob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.personalInfo], .days(7), "missing key still backfills")
        XCTAssertTrue(result.report.isEmpty,
                      "a missing-key backfill is a normal upgrade, not a reported security fallback")
    }

    /// A CORRUPT VALUE inside categoryTTLs (an unknown TTLOption case) IS a reported, security-
    /// relevant fallback: that one key backfills to its default (never keep-forever), every other
    /// key keeps its decoded value, and the report names categoryTTLs.
    func testLoadReportingCorruptCategoryTTLValueIsReportedAndBackfilled() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"categoryTTLs":["text",{"days":{"_0":7}},"credential",{"bogusUnit":{"_0":60}},"color",{"forever":{}}]}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.text], .days(7), "a good sibling value survives")
        XCTAssertEqual(result.settings.categoryTTLs[.color], .forever)
        XCTAssertEqual(result.settings.categoryTTLs[.credential], AppSettings.default.categoryTTLs[.credential],
                       "the corrupt entry backfills to its default, never keep-forever")
        XCTAssertTrue(result.report.fields.contains(where: { $0.hasPrefix("categoryTTLs") }),
                      "a corrupt TTL value is reported (green picks the exact key/prefix form)")
        XCTAssertFalse(result.report.fields.contains(SettingsFallbackReport.wholeBlob))
        XCTAssertTrue(result.report.hasSecurityRelevantFallback, "a TTL is a security-relevant field")
    }

    /// The suppressedNotices sanitize is REPORTED. Dropping a never-suppressible kind (P1 pins the
    /// drop through load()) must also land in the fallback report so the sanitize is visible in the
    /// log, not silent.
    func testLoadReportingSuppressedNoticesSanitizeIsReported() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(Self.pollutedSuppressedNoticesBlob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertFalse(result.settings.suppressedNotices.contains(NoticeKind.clipboardCaptureFailed.rawValue))
        XCTAssertTrue(result.report.fields.contains(where: { $0.contains("suppressedNotices") }),
                      "the write-side sanitize drop must be visible in the report")
    }

    // MARK: - The advisory "settings reset" NoticeKind (new case)

    /// The new kind is advisory and suppressible: it MAY enter suppressedNotices (the user can mute
    /// "some settings were reset"). The never-suppressible invariant is untouched -- only advisory
    /// kinds may be muted, and this one qualifies.
    func testSettingsResetNoticeKindIsAdvisoryAndSuppressible() {
        XCTAssertEqual(NoticeKind.settingsReset.severity, .advisory)
        XCTAssertTrue(NoticeKind.settingsReset.isSuppressible,
                      "the settings-reset advisory must be mutable via Don't-show-again")
        // Once muted, NoticeDecision must stop presenting it (the ordinary advisory contract).
        XCTAssertFalse(NoticeDecision.shouldPresent(kind: .settingsReset,
                                                    suppressed: [NoticeKind.settingsReset.rawValue]))
        XCTAssertTrue(NoticeDecision.shouldPresent(kind: .settingsReset, suppressed: []))
    }

    /// The center's suppress guard ALLOWS the advisory reset kind into suppressedNotices (contrast
    /// the permission kinds, which the guard rejects -- those pins stay untouched).
    @MainActor
    func testNoticeCenterSuppressAllowsSettingsResetKind() {
        final class SettingsBox { var settings: AppSettings = .default }
        let box = SettingsBox()
        let center = NoticeCenter(settings: { box.settings },
                                  mutate: { transform in transform(&box.settings) })

        center.suppress(.settingsReset)
        XCTAssertTrue(box.settings.suppressedNotices.contains(NoticeKind.settingsReset.rawValue),
                      "an advisory reset kind may be muted")
    }

    // MARK: - Coverage: per-field tolerance breadth

    /// Wrong JSON TYPE (not just an unknown enum raw value) on several fields at once: a string where
    /// an Int is expected, an object where a Bool is expected, a number where a Bool is expected. Each
    /// falls back to its own default AND is named; nothing throws the whole blob away.
    func testWrongJSONTypePerFieldFallsBackAndReports() {
        let (store, defaults, key) = makeStore()
        let blob = #"{"maxItems":"lots","autoPasteEnabled":{"on":true},"requireTouchIDForCredentials":42}"#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.maxItems, AppSettings.default.maxItems,
                       "a string where an Int is expected falls back to the default")
        XCTAssertEqual(result.settings.autoPasteEnabled, AppSettings.default.autoPasteEnabled,
                       "an object where a Bool is expected falls back to the default")
        XCTAssertEqual(result.settings.requireTouchIDForCredentials, AppSettings.default.requireTouchIDForCredentials,
                       "a number where a Bool is expected falls back to the default")
        XCTAssertTrue(result.report.fields.isSuperset(of: ["maxItems", "autoPasteEnabled", "requireTouchIDForCredentials"]),
                      "every wrong-type field is named in the report")
        XCTAssertTrue(result.report.hasSecurityRelevantFallback,
                      "autoPasteEnabled + requireTouchIDForCredentials are security fields")
    }

    /// MULTIPLE bad fields in one blob: each corrupt field is named, and every clean sibling keeps its
    /// decoded value. The report is the union of the bad fields, never the whole blob.
    func testMultipleBadFieldsEachNamedCleanSiblingsSurvive() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"maxItems":4242,"requireTouchIDOnOpen":"nope","maskWhileRecording":123,"autoPasteEnabled":false,"idleLockSeconds":{"x":1},"rowDensity":"ultrawide"}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        // Clean siblings survive.
        XCTAssertEqual(result.settings.maxItems, 4242)
        XCTAssertFalse(result.settings.autoPasteEnabled)
        // Corrupt fields fall back.
        XCTAssertEqual(result.settings.requireTouchIDOnOpen, AppSettings.default.requireTouchIDOnOpen)
        XCTAssertEqual(result.settings.maskWhileRecording, AppSettings.default.maskWhileRecording)
        XCTAssertEqual(result.settings.idleLockSeconds, AppSettings.default.idleLockSeconds)
        XCTAssertEqual(result.settings.rowDensity, .comfortable)
        // Each bad field is named; no whole-blob sentinel.
        XCTAssertEqual(result.report.fields,
                       ["requireTouchIDOnOpen", "maskWhileRecording", "idleLockSeconds", "rowDensity"],
                       "exactly the four corrupt fields, each by name")
        XCTAssertFalse(result.report.fields.contains(SettingsFallbackReport.wholeBlob))
    }

    /// A corrupt SECURITY field vs a corrupt COSMETIC field, driven all the way through the pure
    /// mapping the app calls: the security fallback produces a notice, the cosmetic-only fallback
    /// produces nothing. Ties the report gate (`hasSecurityRelevantFallback`) to the notice decision.
    func testSecurityFallbackFiresNoticeCosmeticOnlyDoesNot() {
        let (store, defaults, key) = makeStore()

        defaults.set(Data(#"{"requireTouchIDOnOpen":"nope"}"#.utf8), forKey: key)
        let securityResult = store.loadReporting()
        XCTAssertNotNil(SettingsResetNotice.mapping(for: securityResult.report),
                        "a corrupt auth gate fires the reset notice")

        defaults.set(Data(#"{"rowDensity":"ultrawide"}"#.utf8), forKey: key)
        let cosmeticResult = store.loadReporting()
        XCTAssertTrue(cosmeticResult.report.fields.contains("rowDensity"), "the cosmetic fallback is still recorded")
        XCTAssertNil(SettingsResetNotice.mapping(for: cosmeticResult.report),
                     "a cosmetic-only fallback (rowDensity) fires no notice")
    }

    // MARK: - Coverage: decodeCategoryTTLs positions and key/value corruption

    /// SECURITY PIN: every `PrimaryType` case must have an explicit entry in
    /// `AppSettings.default.categoryTTLs`. `decodeCategoryTTLs` seeds its result from this map before
    /// walking the wire array, so a future case added to `PrimaryType` without a matching default
    /// entry would silently recreate the exact absence-means-forever defect this fix exists to close
    /// (CLAUDE.md §6: absence is never an implicit keep-forever) -- for every blob, not just a
    /// corrupt one.
    func testDefaultCategoryTTLsCoverEveryPrimaryType() {
        XCTAssertEqual(Set(AppSettings.default.categoryTTLs.keys), Set(PrimaryType.allCases))
    }

    /// Corrupt entry FIRST: the siblings that come AFTER it in the alternating array still decode.
    /// (`superDecoder()` walks element by element, so one bad value never desyncs the walk.)
    func testCorruptCategoryTTLFirstEntrySiblingsAfterSurvive() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"categoryTTLs":["text",{"bogusUnit":{"_0":1}},"link",{"minutes":{"_0":5}},"code",{"hours":{"_0":2}}]}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.text], AppSettings.default.categoryTTLs[.text],
                       "the corrupt first entry backfills to its default, never keep-forever")
        XCTAssertEqual(result.settings.categoryTTLs[.link], .minutes(5), "a sibling after the corrupt entry survives")
        XCTAssertEqual(result.settings.categoryTTLs[.code], .hours(2), "and so does the next sibling")
        XCTAssertTrue(result.report.fields.contains("categoryTTLs"))
        XCTAssertTrue(result.report.hasSecurityRelevantFallback)
    }

    /// Corrupt entry in the MIDDLE: siblings BEFORE and AFTER both survive.
    func testCorruptCategoryTTLMiddleEntrySiblingsBeforeAndAfterSurvive() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"categoryTTLs":["link",{"minutes":{"_0":5}},"credential",{"bogusUnit":{"_0":9}},"code",{"hours":{"_0":2}}]}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.link], .minutes(5), "a sibling before the corrupt entry survives")
        XCTAssertEqual(result.settings.categoryTTLs[.code], .hours(2), "a sibling after the corrupt entry survives")
        XCTAssertEqual(result.settings.categoryTTLs[.credential], AppSettings.default.categoryTTLs[.credential],
                       "the corrupt middle entry backfills to the 60s default, never keep-forever")
        XCTAssertTrue(result.report.fields.contains("categoryTTLs"))
    }

    /// Corrupt entry LAST: the siblings before it survive and the trailing bad value is backfilled.
    func testCorruptCategoryTTLLastEntrySiblingsBeforeSurvive() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"categoryTTLs":["link",{"minutes":{"_0":5}},"code",{"hours":{"_0":2}},"other",{"bogusUnit":{"_0":3}}]}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.link], .minutes(5))
        XCTAssertEqual(result.settings.categoryTTLs[.code], .hours(2))
        XCTAssertEqual(result.settings.categoryTTLs[.other], AppSettings.default.categoryTTLs[.other],
                       "the corrupt last entry backfills to its default")
        XCTAssertTrue(result.report.fields.contains("categoryTTLs"))
    }

    /// KEY-level corruption is distinct from VALUE-level: an unknown PrimaryType raw KEY (a category
    /// this build doesn't know) is dropped silently as forward-compat, NOT reported, and its
    /// well-formed siblings still decode. Contrast the corrupt-VALUE cases above, which do report.
    func testUnknownCategoryTTLKeyIsSkippedSilently() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"categoryTTLs":["text",{"minutes":{"_0":5}},"futuristicCategory",{"days":{"_0":99}},"color",{"hours":{"_0":3}}]}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.text], .minutes(5), "the known key before the unknown one decodes")
        XCTAssertEqual(result.settings.categoryTTLs[.color], .hours(3), "the known key after the unknown one decodes")
        XCTAssertEqual(result.settings.categoryTTLs[.credential], AppSettings.default.categoryTTLs[.credential],
                       "a category the blob never mentions keeps its seeded default")
        XCTAssertTrue(result.report.isEmpty,
                      "an unknown category KEY is forward-compat, not a reported fallback")
    }

    /// categoryTTLs present but NOT an array (a JSON object): `nestedUnkeyedContainer` fails, so the
    /// whole map falls back to the default AND is reported. The wrong-container-shape arm, distinct
    /// from a per-entry value corruption.
    func testCorruptCategoryTTLContainerShapeIsReportedAndDefaulted() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"categoryTTLs":{"text":"x"}}"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs, AppSettings.default.categoryTTLs,
                       "a non-array categoryTTLs falls back to the full default map, never a nil entry")
        XCTAssertTrue(result.report.fields.contains("categoryTTLs"))
        XCTAssertTrue(result.report.hasSecurityRelevantFallback)
    }

    /// Duplicate category KEY in the alternating array: the decode is last-wins (`result[category] =
    /// value` overwrites). Pins the actual behavior so a future refactor can't silently flip it.
    func testDuplicateCategoryTTLKeyLastWins() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"categoryTTLs":["text",{"minutes":{"_0":5}},"text",{"hours":{"_0":2}}]}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.text], .hours(2),
                       "a duplicate category key resolves last-wins")
        XCTAssertTrue(result.report.isEmpty, "two valid entries for one key is not a corruption")
    }

    /// An ODD-length categoryTTLs array (a key with no value) hits the malformed-pair `break`: the
    /// walk stops at the dangling key, siblings before it survive, and the dangling category keeps its
    /// safe seeded default (never keep-forever). This structural truncation is now REPORTED, exactly
    /// like a corrupt VALUE at the same array position -- a break is a break, whatever shape it took.
    /// Note: the seeded default isn't always FINITE (`.color`'s is `.forever` by design), so the
    /// invariant this test pins is "every category has an explicit entry," never "every TTL expires."
    func testOddLengthCategoryTTLArrayStopsAtDanglingKeyKeepsSafeDefault() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"categoryTTLs":["link",{"minutes":{"_0":5}},"code"]}"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.link], .minutes(5), "the complete pair before the dangling key decodes")
        XCTAssertEqual(result.settings.categoryTTLs[.code], AppSettings.default.categoryTTLs[.code],
                       "the dangling key keeps its safe default, never a keep-forever nil")
        XCTAssertEqual(Set(result.settings.categoryTTLs.keys), Set(PrimaryType.allCases),
                       "every category has an explicit seeded entry, never an absent one")
        XCTAssertTrue(result.report.fields.contains("categoryTTLs"),
                      "a dangling key is a structural truncation and must now be reported, not silent")
    }

    /// MID-ARRAY key corruption, distinct from the trailing dangling-key case above: the key
    /// element itself is not a string (a JSON number), so `String(from: keyDecoder)` throws and the
    /// malformed-pair guard breaks before the walk can even check whether a value follows. Pairs
    /// AFTER the bad key are lost too, even though they are individually well-formed in the source
    /// blob -- that truncation is acceptable (every lost category still gets its seeded default,
    /// never keep-forever). What is not acceptable is the SILENCE: today this break records
    /// nothing, so the report stays empty even though categoryTTLs was reset past that point.
    /// RED today: report.fields is empty.
    func testMidArrayCorruptCategoryTTLKeyIsReportedAndLaterPairsCovered() {
        let (store, defaults, key) = makeStore()
        let blob = #"""
        {"categoryTTLs":["text",{"days":{"_0":7}},123,{"minutes":{"_0":5}},"code",{"hours":{"_0":2}},"other",{"days":{"_0":30}}]}
        """#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.categoryTTLs[.text], .days(7), "the pair before the non-string key still decodes")
        // Truncated, not misread: every category the walk never reached ends at its seeded default.
        XCTAssertEqual(result.settings.categoryTTLs[.code], AppSettings.default.categoryTTLs[.code],
                       "a well-formed pair AFTER the bad key is still cut off by the break -- acceptable")
        XCTAssertEqual(result.settings.categoryTTLs[.other], AppSettings.default.categoryTTLs[.other])
        XCTAssertEqual(result.settings.categoryTTLs[.credential], AppSettings.default.categoryTTLs[.credential])
        XCTAssertTrue(result.report.fields.contains("categoryTTLs"),
                      "a mid-array non-string key must be REPORTED, not silently swallowed")
        XCTAssertNotNil(SettingsResetNotice.mapping(for: result.report),
                        "a reported categoryTTLs fallback is security-relevant, so the settingsReset gate fires")
    }

    // MARK: - Coverage: decodeSuppressedNotices

    /// An UNKNOWN raw string in suppressedNotices (a kind a future build defines) is KEPT, not
    /// dropped: this build can't judge whether it's suppressible, so it leaves it alone and does not
    /// crash. Only KNOWN never-suppressible kinds are sanitized out.
    func testUnknownSuppressedNoticeRawIsKept() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"suppressedNotices":["someFutureKind","oversizedImageSkipped"]}"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertTrue(result.settings.suppressedNotices.contains("someFutureKind"),
                      "an unknown future kind is left alone, not dropped")
        XCTAssertTrue(result.settings.suppressedNotices.contains(NoticeKind.oversizedImageSkipped.rawValue))
        XCTAssertFalse(result.report.fields.contains("suppressedNotices.sanitized"),
                       "keeping an unknown kind is not a sanitize event")
    }

    /// A suppressedNotices set of ONLY never-suppressible kinds sanitizes to empty and reports the
    /// drop. The write-side close of NoticeDecision's read-side defense, at the extreme.
    func testAllNonSuppressibleSuppressedNoticesSanitizeToEmptyAndReport() {
        let (store, defaults, key) = makeStore()
        let blob = #"{"suppressedNotices":["clipboardCaptureFailed","watchedFolderAccessLost","clipboardAccessNeeded"]}"#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertTrue(result.settings.suppressedNotices.isEmpty,
                      "every never-suppressible kind is stripped, leaving nothing muted")
        XCTAssertTrue(result.report.fields.contains("suppressedNotices.sanitized"),
                      "the drop is reported, not silent")
        XCTAssertTrue(result.report.hasSecurityRelevantFallback)
    }

    /// The advisory settingsReset kind, if persisted in suppressedNotices (the user muted "some
    /// settings were reset"), SURVIVES decode: it is suppressible, so the sanitize keeps it. Guards
    /// against the sanitize being too aggressive and un-muting a legitimately muted advisory.
    func testSettingsResetPersistedInSuppressedNoticesSurvivesDecode() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"suppressedNotices":["settingsReset"]}"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertTrue(result.settings.suppressedNotices.contains(NoticeKind.settingsReset.rawValue),
                      "a suppressible advisory the user muted must survive decode")
        XCTAssertFalse(result.report.fields.contains("suppressedNotices.sanitized"),
                       "keeping a suppressible kind is not a sanitize event")
    }

    // MARK: - Coverage: report integrity (§6) -- no value can reach a user-facing string

    /// Plant distinctive sentinel VALUES in corrupt security fields, decode, and drive the report
    /// through the pure mapping. The report carries field IDENTIFIERS only, so no sentinel may appear
    /// in the log line, the notice title, or the notice message. A behavioral pin on the structural
    /// can't-leak claim (SettingsFallbackReport is a Set<String> of names, never values).
    func testPoisonedBlobLeaksNoSettingsValueIntoAnyUserFacingString() throws {
        let (store, defaults, key) = makeStore()
        // idleLockSeconds is a VALID distinctive number (decodes clean, so it isn't even in the
        // report); the three string sentinels are wrong-typed and fall back. None may leak.
        let sentinels = ["ZZZ_AUTH_SENTINEL", "ZZZ_MASK_SENTINEL", "ZZZ_DENY_SENTINEL", "13570246"]
        let blob = #"{"requireTouchIDOnOpen":"ZZZ_AUTH_SENTINEL","maskWhileRecording":"ZZZ_MASK_SENTINEL","deniedBundleIDs":"ZZZ_DENY_SENTINEL","idleLockSeconds":13570246}"#
        defaults.set(Data(blob.utf8), forKey: key)

        let result = store.loadReporting()
        let mapping = try XCTUnwrap(SettingsResetNotice.mapping(for: result.report),
                                    "corrupt auth/mask/deny fields are security-relevant, so a notice fires")
        let userFacing = [mapping.logMessage, mapping.notice.title, mapping.notice.message]
        for surface in userFacing {
            for sentinel in sentinels {
                XCTAssertFalse(surface.contains(sentinel),
                               "no settings value may reach a user-facing string; \(sentinel) leaked into \"\(surface)\"")
            }
        }
        // Honesty guard: the log line DOES carry the field identifiers, so the negatives above aren't
        // trivially passing against an empty string.
        XCTAssertTrue(mapping.logMessage.contains("requireTouchIDOnOpen"))
        XCTAssertTrue(mapping.logMessage.contains("deniedBundleIDs"))
    }

    // MARK: - Coverage: loadReporting tiers (whole-blob fallback shapes)

    /// Empty stored Data (a truncated/cleared write) is non-nil but unparseable: tier (a) whole-blob,
    /// security-relevant. Distinct from a MISSING blob (first launch), which reports empty.
    func testLoadReportingEmptyDataReportsWholeBlob() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings, .default)
        XCTAssertTrue(result.report.fields.contains(SettingsFallbackReport.wholeBlob))
        XCTAssertTrue(result.report.hasSecurityRelevantFallback)
    }

    /// Valid JSON whose top level is NOT an object (array / string / number): `container(keyedBy:)`
    /// throws, so init(from:) throws, so the decode degrades whole-blob. All three shapes.
    func testLoadReportingNonObjectJSONReportsWholeBlob() {
        for blob in ["[1,2,3]", #""hello""#, "42"] {
            let (store, defaults, key) = makeStore()
            defaults.set(Data(blob.utf8), forKey: key)

            let result = store.loadReporting()
            XCTAssertEqual(result.settings, .default, "\(blob) degrades to default")
            XCTAssertTrue(result.report.fields.contains(SettingsFallbackReport.wholeBlob),
                          "\(blob) is valid JSON but not a settings object, so it reports whole-blob")
            XCTAssertTrue(result.report.hasSecurityRelevantFallback)
        }
    }

    /// Truncated JSON (a write cut mid-object) is unparseable: tier (a) whole-blob.
    func testLoadReportingTruncatedJSONReportsWholeBlob() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"maxItems":25,"requireTouchIDOnOpen":tr"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings, .default)
        XCTAssertTrue(result.report.fields.contains(SettingsFallbackReport.wholeBlob))
        XCTAssertTrue(result.report.hasSecurityRelevantFallback)
    }

    // MARK: - Coverage: round trips (wire format unchanged; stale keys don't spam the notice)

    /// Encode `.default` with the real encoder, decode through loadReporting: an empty report. The
    /// happy-path regression guard for the explicit CodingKeys change -- a synthesized-vs-explicit
    /// mismatch would surface here as spurious fallbacks on a clean blob.
    func testEncodedDefaultLoadReportingHasEmptyReport() throws {
        let (store, defaults, key) = makeStore()
        let data = try JSONEncoder().encode(AppSettings.default)
        defaults.set(data, forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings, .default)
        XCTAssertTrue(result.report.isEmpty, "a freshly encoded default round-trips with no fallback")
    }

    /// A blob carrying a STALE unknown key removed by an earlier fix (fix-25's `showRealSecretSize`)
    /// decodes clean with an EMPTY report: an ignored unknown key is not a fallback event. Pins that
    /// stale keys never spam the reset notice.
    func testStaleUnknownKeyBlobDecodesCleanWithEmptyReport() {
        let (store, defaults, key) = makeStore()
        defaults.set(Data(#"{"maxItems":4242,"showRealSecretSize":true,"secretMaskStyle":"showTail"}"#.utf8), forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.maxItems, 4242, "known fields still decode")
        XCTAssertEqual(result.settings.secretMaskStyle, .showTail)
        XCTAssertTrue(result.report.isEmpty,
                      "an ignored stale/unknown key is not a fallback, so it fires no notice")
    }

    /// MUTATION HONESTY + wire-format regression guard. A customized settings value -- a non-default
    /// value in each type class (Int, Bool, enum, Set<String>, [WatchedFolder], and a dictionary
    /// entry) -- survives an encode/loadReporting round trip with an EMPTY report. If `decodeOrDefault`
    /// silently returned the default for any PRESENT VALID field, one of these would revert and the
    /// test would fail; if the explicit CodingKeys changed the wire format, the report wouldn't be empty.
    func testCustomizedSettingsRoundTripSurvivesWithEmptyReport() throws {
        let (store, defaults, key) = makeStore()
        var s = AppSettings.default
        s.maxItems = 4242                                   // Int
        s.requireTouchIDOnOpen = true                       // Bool (default false)
        s.secretMaskStyle = .showTail                       // enum (default hideAll)
        s.deniedBundleIDs = ["com.mutation.test"]           // Set<String>
        s.watchedFolders = [WatchedFolder(displayName: "Shots", bookmarkData: Data([9, 9, 9]))]  // array
        s.categoryTTLs[.text] = .minutes(15)                // dictionary entry (default .days(7))
        let data = try JSONEncoder().encode(s)
        defaults.set(data, forKey: key)

        let result = store.loadReporting()
        XCTAssertEqual(result.settings.maxItems, 4242, "a present valid Int survives decode")
        XCTAssertTrue(result.settings.requireTouchIDOnOpen, "a present valid Bool survives decode")
        XCTAssertEqual(result.settings.secretMaskStyle, .showTail, "a present valid enum survives decode")
        XCTAssertEqual(result.settings.deniedBundleIDs, ["com.mutation.test"], "a present valid Set<String> survives decode")
        XCTAssertEqual(result.settings.watchedFolders.first?.displayName, "Shots", "a present valid array survives decode")
        XCTAssertEqual(result.settings.categoryTTLs[.text], .minutes(15), "a present valid dictionary entry survives decode")
        XCTAssertEqual(result.settings, s, "the whole customized value round-trips byte-for-byte")
        XCTAssertTrue(result.report.isEmpty, "a clean customized blob fires no fallback")
    }

    // MARK: - Coverage: NoticeCenter surface for the settingsReset advisory

    /// A muted settingsReset never surfaces: `post` drops it before it becomes an entry, so it isn't
    /// listed and lights no badge. The ordinary advisory-suppression contract, pinned for the new kind.
    @MainActor
    func testSuppressedSettingsResetIsNotSurfaced() {
        final class SettingsBox { var settings: AppSettings = .default }
        let box = SettingsBox()
        box.settings.suppressedNotices = [NoticeKind.settingsReset.rawValue]
        let center = NoticeCenter(settings: { box.settings },
                                  mutate: { transform in transform(&box.settings) })

        center.post(.settingsReset())
        XCTAssertFalse(center.listed.contains { $0.kind == .settingsReset },
                       "a muted settings-reset advisory must not surface")
        XCTAssertNil(center.badgeSeverity, "a suppressed advisory lights no badge")
    }

    /// The never-suppressible guard is UNTOUCHED by fix-17: `suppress` still rejects a permission kind
    /// (release-blocker invariant). Guards against the new suppressible kind loosening the guard.
    @MainActor
    func testNoticeCenterSuppressStillRejectsPermissionKind() {
        final class SettingsBox { var settings: AppSettings = .default }
        let box = SettingsBox()
        let center = NoticeCenter(settings: { box.settings },
                                  mutate: { transform in transform(&box.settings) })

        center.suppress(.clipboardCaptureFailed)
        XCTAssertFalse(box.settings.suppressedNotices.contains(NoticeKind.clipboardCaptureFailed.rawValue),
                       "a permission kind can never be muted (release-blocker invariant)")
    }
}
