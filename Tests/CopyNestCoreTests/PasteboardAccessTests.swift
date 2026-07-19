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
    // fix-12: .default maps to .systemDefault, NOT .ask (the ui-15 defer gate must never
    // swallow the OS's "no choice yet" state as if the user were mid-decision).
    func testMapsAllFourBehaviors() {
        if #available(macOS 15.4, *) {
            XCTAssertEqual(PasteboardAccess(.alwaysAllow), .allow)
            XCTAssertEqual(PasteboardAccess(.ask), .ask)
            XCTAssertEqual(PasteboardAccess(.alwaysDeny), .deny)
            XCTAssertEqual(PasteboardAccess(.default), .systemDefault)
        } else {
            XCTFail("test host is below macOS 15.4; the accessBehavior mapper cannot be exercised")
        }
    }

    // 2. fix-12 regression pin: .default must map to its own distinct proceed value, never
    // .ask (that would re-trigger the ui-15 defer gate on every fresh install) and never
    // .deny (an unset choice must not silently stop capture).
    func testDefaultIsDistinctFromAskAndDeny() {
        if #available(macOS 15.4, *) {
            XCTAssertEqual(PasteboardAccess(.default), .systemDefault)
            XCTAssertNotEqual(PasteboardAccess(.default), .ask,
                              "an unset accessBehavior (.default) must never re-enter the .ask defer gate")
            XCTAssertNotEqual(PasteboardAccess(.default), .deny,
                              "an unset accessBehavior (.default) must never map to the hardest stop")
        } else {
            XCTFail("test host is below macOS 15.4; the accessBehavior mapper cannot be exercised")
        }
    }

    // 3. The cases compare as the handle() short-circuit uses them (`== .deny`, `== .ask`). A
    // cheap guard that every proceed value (including the new .systemDefault) is distinct from
    // both gates.
    func testEnumEquatableForDenyAndUnknown() {
        XCTAssertEqual(PasteboardAccess.deny, .deny)
        XCTAssertNotEqual(PasteboardAccess.unknown, .deny)
        XCTAssertNotEqual(PasteboardAccess.allow, .deny)
        XCTAssertNotEqual(PasteboardAccess.ask, .deny)
        XCTAssertNotEqual(PasteboardAccess.systemDefault, .deny)
        XCTAssertNotEqual(PasteboardAccess.systemDefault, .ask)
    }
}
#endif
