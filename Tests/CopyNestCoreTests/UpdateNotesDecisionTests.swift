// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The pure update-notes core. Two load-bearing behaviors here are security/UX invariants,
/// not cosmetics: a fresh install must NEVER be greeted with a changelog, and the version
/// compare must be NUMERIC (1.10 > 1.9), not lexical. Both are asserted directly below.
final class UpdateNotesDecisionTests: XCTestCase {

    // MARK: - Decision matrix

    /// A first-run user (no recorded version) is greeted by onboarding, not "what's new
    /// since a version you never ran". No pop, no badge, but the marker advances silently so
    /// the NEXT real upgrade is the first one that pops.
    func testFreshInstallDoesNotPopButStoresSilently() {
        let outcome = UpdateNotesDecision.evaluate(
            currentVersion: "0.1.0",
            lastSeenVersion: nil,
            showUpdateNotesOnLaunch: true,
            hasNotesForCurrent: true
        )
        XCTAssertFalse(outcome.autoShow, "a fresh install must never auto-show a changelog")
        XCTAssertFalse(outcome.badge, "a fresh install must not badge")
        XCTAssertTrue(outcome.storeSilently, "the marker advances silently on first run")
    }

    /// The first-run rule beats the launch preference: even with the flag on, nil lastSeen
    /// still does not pop. The fresh-install guard runs before the flag is ever consulted.
    func testFreshInstallIgnoresFlag() {
        let flagOn = UpdateNotesDecision.evaluate(
            currentVersion: "0.1.0", lastSeenVersion: nil,
            showUpdateNotesOnLaunch: true, hasNotesForCurrent: true
        )
        let flagOff = UpdateNotesDecision.evaluate(
            currentVersion: "0.1.0", lastSeenVersion: nil,
            showUpdateNotesOnLaunch: false, hasNotesForCurrent: true
        )
        XCTAssertFalse(flagOn.autoShow)
        XCTAssertFalse(flagOff.autoShow)
        XCTAssertEqual(flagOn, flagOff, "the flag must not change the fresh-install outcome")
    }

    /// A real upgrade with notes and the flag on: pop once and badge.
    func testAdvanceWithNotesAndFlagOnAutoShowsAndBadges() {
        let outcome = UpdateNotesDecision.evaluate(
            currentVersion: "0.1.0",
            lastSeenVersion: "0.0.9",
            showUpdateNotesOnLaunch: true,
            hasNotesForCurrent: true
        )
        XCTAssertTrue(outcome.autoShow)
        XCTAssertTrue(outcome.badge)
        XCTAssertFalse(outcome.storeSilently, "an advance does not silent-store; the view writes the marker on show")
    }

    /// Opt-out (flag off) suppresses ONLY the auto-popup. The badge + menu entry persist on
    /// an upgrade with notes, until the user actually views them. This is the done-criterion.
    func testAdvanceWithFlagOffBadgesButDoesNotAutoShow() {
        let outcome = UpdateNotesDecision.evaluate(
            currentVersion: "0.1.0",
            lastSeenVersion: "0.0.9",
            showUpdateNotesOnLaunch: false,
            hasNotesForCurrent: true
        )
        XCTAssertFalse(outcome.autoShow, "the opt-out suppresses the launch popup")
        XCTAssertTrue(outcome.badge, "the badge persists regardless of the launch flag")
        XCTAssertFalse(outcome.storeSilently)
    }

    /// Same version as last seen: nothing at all. No pop, no badge, no store.
    func testEqualVersionDoesNothing() {
        let outcome = UpdateNotesDecision.evaluate(
            currentVersion: "0.1.0",
            lastSeenVersion: "0.1.0",
            showUpdateNotesOnLaunch: true,
            hasNotesForCurrent: true
        )
        XCTAssertFalse(outcome.autoShow)
        XCTAssertFalse(outcome.badge)
        XCTAssertFalse(outcome.storeSilently)
    }

    /// Downgrade / rollback (current < last seen): nothing pops, nothing badges, and the
    /// marker is NOT rewritten downward. Keeping the high-water mark means a later re-upgrade
    /// to a version they already saw correctly shows nothing.
    func testDowngradeDoesNotPopAndDoesNotRewriteMarker() {
        let outcome = UpdateNotesDecision.evaluate(
            currentVersion: "0.0.9",
            lastSeenVersion: "0.1.0",
            showUpdateNotesOnLaunch: true,
            hasNotesForCurrent: true
        )
        XCTAssertFalse(outcome.autoShow)
        XCTAssertFalse(outcome.badge)
        XCTAssertFalse(outcome.storeSilently, "never rewrite lastSeenVersion downward")
    }

    /// An upgrade to a version that simply has no notes entry: never show an empty What's
    /// New and never badge, but advance the marker so we stop re-checking that version.
    func testAdvanceWithNoNotesStoresSilentlyNoBadge() {
        let outcome = UpdateNotesDecision.evaluate(
            currentVersion: "0.2.0",
            lastSeenVersion: "0.1.0",
            showUpdateNotesOnLaunch: true,
            hasNotesForCurrent: false
        )
        XCTAssertFalse(outcome.autoShow)
        XCTAssertFalse(outcome.badge)
        XCTAssertTrue(outcome.storeSilently, "advance the marker past a notes-less version")
    }

    /// The badge is a pure function of the inputs, so a re-query (e.g. the menu feed asking
    /// "is there an unseen badge?" on a non-launch tick) returns the same badge without any
    /// state change. The decision carries no hidden state between calls.
    func testBadgePersistsAcrossRepeatedNonLaunchQueries() {
        let inputs = (current: "0.1.0", lastSeen: "0.0.9")
        let first = UpdateNotesDecision.evaluate(
            currentVersion: inputs.current, lastSeenVersion: inputs.lastSeen,
            showUpdateNotesOnLaunch: false, hasNotesForCurrent: true
        )
        let second = UpdateNotesDecision.evaluate(
            currentVersion: inputs.current, lastSeenVersion: inputs.lastSeen,
            showUpdateNotesOnLaunch: false, hasNotesForCurrent: true
        )
        XCTAssertTrue(first.badge)
        XCTAssertEqual(first, second, "the badge state is stable across repeated queries")
    }

    // MARK: - Version.compare edge cases (the off-by-one-prone seam)

    func testCompareEqual() {
        XCTAssertEqual(Version.compare("1.0.0", "1.0.0"), .orderedSame)
    }

    /// The shorter side zero-pads, so "1.0" and "1.0.0" are equal.
    func testCompareTwoVsThreeComponentsZeroPads() {
        XCTAssertEqual(Version.compare("1.0", "1.0.0"), .orderedSame)
        XCTAssertEqual(Version.compare("1.0.0", "1.0"), .orderedSame)
    }

    func testComparePatchAdvance() {
        XCTAssertEqual(Version.compare("1.0.1", "1.0"), .orderedDescending)
        XCTAssertEqual(Version.compare("1.0.0", "1.0.1"), .orderedAscending)
    }

    /// A minor bump outranks a patch: 1.2 (== 1.2.0) is greater than 1.0.9.
    func testCompareMinorBeatsPatch() {
        XCTAssertEqual(Version.compare("1.2", "1.0.9"), .orderedDescending)
        XCTAssertEqual(Version.compare("1.0.9", "1.2"), .orderedAscending)
    }

    func testCompareMajor() {
        XCTAssertEqual(Version.compare("2.0.0", "1.9.9"), .orderedDescending)
    }

    /// THE classic trap: a lexical compare would put "1.10" below "1.9". The compare is
    /// numeric per component, so 1.10 > 1.9. This is load-bearing correctness.
    func testCompareDoubleDigitComponentsIsNumericNotLexical() {
        XCTAssertEqual(Version.compare("1.10.0", "1.9.0"), .orderedDescending)
        XCTAssertEqual(Version.compare("1.10", "1.9"), .orderedDescending)
        // Single-component forms hit the same numeric path.
        XCTAssertEqual(Version.compare("2", "1.9"), .orderedDescending)
    }

    /// A stray non-numeric component reads as 0 (safe), so "1.0.x" compares equal to "1.0.0"
    /// rather than throwing or sorting unpredictably.
    func testCompareNonNumericComponentDegradesToZero() {
        XCTAssertEqual(Version.compare("1.0.x", "1.0.0"), .orderedSame)
        XCTAssertEqual(Version.compare("garbage", "0.0.0"), .orderedSame)
    }

    /// The empty string parses to no components, all zero-padded, so it equals "0.0.0" and is
    /// not an advance over any real version. The "0.0.0" missing-bundle-key fallback likewise
    /// never out-ranks a shipped version (it only ever decides "not an advance, nothing pops").
    func testCompareEmptyAndZeroFallbackAreNotAnAdvance() {
        XCTAssertEqual(Version.compare("", "0.0.0"), .orderedSame)
        XCTAssertEqual(Version.compare("0.0.0", "0.1.0"), .orderedAscending)
        XCTAssertEqual(Version.compare("0.0.0", "0.0.0"), .orderedSame)
    }

    /// Int parsing drops leading zeros, so "1.01" == "1.1".
    func testCompareLeadingZeros() {
        XCTAssertEqual(Version.compare("1.01", "1.1"), .orderedSame)
    }
}
