// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// Guards the stable `action` column + JSON export: every NoticeAction round-trips through its
/// logToken, and an unknown token decodes to nil (a future blob can't crash an old build). A new
/// case with no token fails the round-trip here.
final class NoticeActionLogTokenTests: XCTestCase {
    /// NoticeAction is not CaseIterable; this list IS the coverage contract. A new case must be
    /// added here too, and will fail the round-trip below until it gets a logToken.
    private let allCases: [NoticeAction] = [
        .raiseLimit, .disableCapture, .suppressAdvisory, .later,
        .dismiss, .grantFolderAccess, .stopWatchingFolder, .disableFolderWatching,
        .reviewPermissions, .grantClipboardAccess, .openScreenRecordingSettings,
    ]

    func testActionTokenRoundTripsForEveryCase() {
        for action in allCases {
            XCTAssertEqual(NoticeAction(logToken: action.logToken), action,
                           "\(action) must round-trip through its logToken")
        }
        // Tokens must be distinct so the column can't collapse two actions.
        XCTAssertEqual(Set(allCases.map(\.logToken)).count, allCases.count, "logTokens are unique")
    }

    func testUnknownTokenReturnsNil() {
        XCTAssertNil(NoticeAction(logToken: "not-a-real-token"))
        XCTAssertNil(NoticeAction(logToken: ""))
    }
}
