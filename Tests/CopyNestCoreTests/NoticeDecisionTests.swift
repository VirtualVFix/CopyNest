// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

final class NoticeDecisionTests: XCTestCase {
    func testAdvisoryPresentsUnlessSuppressed() {
        XCTAssertTrue(NoticeDecision.shouldPresent(kind: .oversizedImageSkipped, suppressed: []))
        XCTAssertFalse(NoticeDecision.shouldPresent(
            kind: .oversizedImageSkipped,
            suppressed: [NoticeKind.oversizedImageSkipped.rawValue]))
    }

    // The security invariant, at the decision layer: a permission kind presents even if its raw
    // value somehow ended up in the muted set. (The center's guard makes that impossible to write,
    // but the decision must be correct regardless.)
    func testPermissionAlwaysPresentsEvenIfRawValueInSuppressedSet() {
        for kind in [NoticeKind.clipboardCaptureFailed, .watchedFolderAccessLost] {
            XCTAssertTrue(NoticeDecision.shouldPresent(kind: kind, suppressed: [kind.rawValue]),
                          "\(kind.rawValue) is action-needed and can never be muted")
        }
    }

    // Test 20: the precedence helper keeps permission-over-advisory (the retargeted old test).
    func testBadgePrecedenceHelper() {
        XCTAssertNil(NoticeDecision.badge(forActive: []))

        let advisory = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        XCTAssertEqual(NoticeDecision.badge(forActive: [advisory]), .advisory)

        let permission = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        XCTAssertEqual(NoticeDecision.badge(forActive: [permission]), .permission)
        XCTAssertEqual(NoticeDecision.badge(forActive: [advisory, permission]), .permission,
                       "permission outranks advisory")

        let failure = UserNotice.captureFailed(reason: .storeWrite)
        XCTAssertEqual(NoticeDecision.badge(forActive: [advisory, failure]), .permission,
                       "a capture failure is permission-severity and outranks advisory")
    }

    // Test 18: the badge reads the ACTIVE slice only — a snoozed/closed notice never lights it.
    func testBadgeIsActiveSliceOnly() {
        let advisory = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        let permission = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")

        // An active advisory + a snoozed permission -> the snoozed permission does NOT win.
        XCTAssertEqual(
            NoticeDecision.badge(for: [
                NoticeEntry(notice: advisory, state: .active),
                NoticeEntry(notice: permission, state: .snoozed),
            ]),
            .advisory, "a snoozed permission notice does not light the badge")

        // A single closed permission -> no badge at all.
        XCTAssertNil(NoticeDecision.badge(for: [NoticeEntry(notice: permission, state: .closed)]))

        // An active permission + a snoozed advisory -> permission.
        XCTAssertEqual(
            NoticeDecision.badge(for: [
                NoticeEntry(notice: permission, state: .active),
                NoticeEntry(notice: advisory, state: .snoozed),
            ]),
            .permission)
    }

    // Test 19: the slices partition by state. active = active only; listed = active ∪ snoozed;
    // inbox = all (active ∪ snoozed ∪ closed).
    func testSlicesPartitionByState() {
        let active = UserNotice.captureFailed(reason: .unreadable)            // active
        let snoozed = UserNotice.oversizedImage(limitBytes: 1024)             // snoozed
        let closed = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "C")  // closed
        let entries = [
            NoticeEntry(notice: active, state: .active),
            NoticeEntry(notice: snoozed, state: .snoozed),
            NoticeEntry(notice: closed, state: .closed),
        ]

        XCTAssertEqual(NoticeDecision.active(entries).map(\.id), [active.id])
        XCTAssertEqual(Set(NoticeDecision.listed(entries).map(\.id)), [active.id, snoozed.id])
        XCTAssertEqual(Set(NoticeDecision.inbox(entries).map(\.id)), [active.id, snoozed.id, closed.id])
    }

    func testSuppressibilityMatchesSeverity() {
        XCTAssertTrue(NoticeKind.oversizedImageSkipped.isSuppressible)
        XCTAssertFalse(NoticeKind.clipboardCaptureFailed.isSuppressible)
        XCTAssertFalse(NoticeKind.watchedFolderAccessLost.isSuppressible)
    }

    // D1: these rawValues persist in suppressedNotices, so renaming a case would orphan an old
    // mute. Each new kind is appended LAST (the CaseIterable-stability discipline) -- fix-17's
    // settingsReset is the newest.
    //
    // fix-21 (test 13, raw-value stability): the two new kinds append LAST, after oversizedTextSkipped.
    // RUNTIME-red today (allCases has 7, this expects 9); green appends `decryptFailure` and
    // `secureEnclaveFallback` to NoticeKind (order is green's call, it updates this pin if it differs).
    func testNoticeKindRawValuesAreStable() {
        XCTAssertEqual(NoticeKind.allCases.map(\.rawValue),
                       ["oversizedImageSkipped", "clipboardCaptureFailed", "watchedFolderAccessLost",
                        "clipboardAccessNeeded", "screenRecordingNeeded", "settingsReset",
                        "oversizedTextSkipped", "decryptFailure", "secureEnclaveFallback"])
    }

    // fix-19 (SECURITY, CLAUDE.md §6: notices are metadata-only): a text-only clip whose every
    // representation is oversized (nothing fit, no image on the board) gets its OWN advisory, since
    // the image advisory would misname it "Screenshot". The new kind mirrors oversizedImageSkipped:
    // advisory severity, suppressible (it CAN enter suppressedNotices -- muting it hides nothing the
    // user needs), and a factory that carries ONLY the byte cap + source name (no content, no real
    // size). Compile-red until green adds `NoticeKind.oversizedTextSkipped` and the matching factory;
    // the name is green's call (the plan allows a rename), and if renamed green updates this pin.
    func testOversizedTextSkippedIsAdvisorySuppressibleMetadataOnly() {
        let notice = UserNotice.oversizedText(limitBytes: 64, sourceApp: "Safari")
        XCTAssertEqual(notice.kind, .oversizedTextSkipped)
        XCTAssertEqual(notice.severity, .advisory, "a nothing-fits text notice is informational, not action-needed")
        XCTAssertTrue(notice.kind.isSuppressible, "an advisory kind can be muted into suppressedNotices")
    }

    // fix-19: the suppression-decision layer for the new advisory kind. It presents when unmuted and
    // is dropped once its raw value is in the muted set (mirrors oversizedImageSkipped) -- muting a
    // "copy too big" advisory hides nothing the user needs, unlike a permission kind.
    func testOversizedTextSkippedPresentsUnlessSuppressed() {
        XCTAssertTrue(NoticeDecision.shouldPresent(kind: .oversizedTextSkipped, suppressed: []))
        XCTAssertFalse(NoticeDecision.shouldPresent(
            kind: .oversizedTextSkipped,
            suppressed: [NoticeKind.oversizedTextSkipped.rawValue]))
    }

    // D2 (SECURITY): the two ui-15 kinds are .permission severity, so isSuppressible is false. A
    // muted clipboard/recording notice would silently disable a capability the user relies on.
    func testNewPermissionKindsNotSuppressible() {
        for kind in [NoticeKind.clipboardAccessNeeded, .screenRecordingNeeded] {
            XCTAssertEqual(kind.severity, .permission, "\(kind.rawValue) is action-needed")
            XCTAssertFalse(kind.isSuppressible, "\(kind.rawValue) can never be muted")
        }
    }

    // D3 (SECURITY): the decision layer presents a ui-15 permission kind even if its raw value
    // somehow leaked into the muted set (the center's guard makes the leak impossible; this is
    // correct regardless).
    func testNewPermissionKindsAlwaysPresentEvenIfMuted() {
        for kind in [NoticeKind.clipboardAccessNeeded, .screenRecordingNeeded] {
            XCTAssertTrue(NoticeDecision.shouldPresent(kind: kind, suppressed: [kind.rawValue]),
                          "\(kind.rawValue) presents even if muted")
        }
    }
}
