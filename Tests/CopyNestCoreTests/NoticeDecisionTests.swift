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

    func testBadgePrecedence() {
        XCTAssertNil(NoticeDecision.badge(for: []))

        let advisory = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        XCTAssertEqual(NoticeDecision.badge(for: [advisory]), .advisory)

        let permission = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        XCTAssertEqual(NoticeDecision.badge(for: [permission]), .permission)
        XCTAssertEqual(NoticeDecision.badge(for: [advisory, permission]), .permission,
                       "permission outranks advisory")

        let failure = UserNotice.captureFailed(reason: .storeWrite)
        XCTAssertEqual(NoticeDecision.badge(for: [advisory, failure]), .permission,
                       "a capture failure is permission-severity and outranks advisory")
    }

    func testSuppressibilityMatchesSeverity() {
        XCTAssertTrue(NoticeKind.oversizedImageSkipped.isSuppressible)
        XCTAssertFalse(NoticeKind.clipboardCaptureFailed.isSuppressible)
        XCTAssertFalse(NoticeKind.watchedFolderAccessLost.isSuppressible)
    }

    // These rawValues persist in suppressedNotices, so renaming a case would orphan an old mute.
    func testNoticeKindRawValuesAreStable() {
        XCTAssertEqual(NoticeKind.allCases.map(\.rawValue),
                       ["oversizedImageSkipped", "clipboardCaptureFailed", "watchedFolderAccessLost"])
    }
}
