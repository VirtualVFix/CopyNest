// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import XCTest
@testable import CopyNestCore

/// The `PasteboardAccess(NSPasteboard.AccessBehavior)` mapper. `NSPasteboard.AccessBehavior`
/// is `@available(macOS 15.4, *)`, so the AppKit-case construction is gated; the CI/dev host
/// is 15.4+ so the gated body runs. If the guard is somehow NOT taken (a sub-15.4 host), the
/// test fails loudly rather than passing with no assertion exercised.
final class PasteboardAccessTests: XCTestCase {
    // 1. Every real SDK case maps to the CopyNest case the capture short-circuit relies on.
    func testMapsAllFourBehaviors() {
        if #available(macOS 15.4, *) {
            XCTAssertEqual(PasteboardAccess(.alwaysAllow), .allow)
            XCTAssertEqual(PasteboardAccess(.ask), .ask)
            XCTAssertEqual(PasteboardAccess(.alwaysDeny), .deny)
            XCTAssertEqual(PasteboardAccess(.default), .ask)
        } else {
            XCTFail("test host is below macOS 15.4; the accessBehavior mapper cannot be exercised")
        }
    }

    // 2. The unset/OS-decides value (.default) must map to a PROCEED value (.ask), never
    // .deny: an unset choice must not silently stop capture.
    func testDefaultProceedsNotDeny() {
        if #available(macOS 15.4, *) {
            XCTAssertNotEqual(PasteboardAccess(.default), .deny,
                              "an unset accessBehavior (.default) must never map to the hardest stop")
            XCTAssertEqual(PasteboardAccess(.default), .ask)
        } else {
            XCTFail("test host is below macOS 15.4; the accessBehavior mapper cannot be exercised")
        }
    }

    // 3. The cases compare as the handle() short-circuit uses them (`== .deny`). A cheap
    // guard that the case the mapper produces for .alwaysDeny is the one the branch checks,
    // and that the proceed values are distinct from it.
    func testEnumEquatableForDenyAndUnknown() {
        XCTAssertEqual(PasteboardAccess.deny, .deny)
        XCTAssertNotEqual(PasteboardAccess.unknown, .deny)
        XCTAssertNotEqual(PasteboardAccess.allow, .deny)
        XCTAssertNotEqual(PasteboardAccess.ask, .deny)
    }
}
#endif
