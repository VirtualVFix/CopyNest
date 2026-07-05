// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// fix-10: the ONE lock predicate for the menu-bar popover's recent-clips feed. Any of
/// three facts locks it -- a locked panel VM, a pending panic/menu re-auth
/// (`mustAuthenticateOnOpen`), or `requireTouchIDOnOpen` itself (a raw setting, not a
/// per-session flag: `openPanel` re-locks on EVERY open while it's on, so "satisfied" is
/// never carried between opens -- see the plan's Decision 1). `recentFetchLimit` is the
/// second half: locked collapses the fetch to a `LIMIT 0` (zero decrypts), unlocked passes
/// the configured count through unchanged.
final class PopoverLockPolicyTests: XCTestCase {
    // MARK: - isLocked: the OR predicate, one fact at a time

    func testAllFalseIsUnlocked() {
        XCTAssertFalse(PopoverLockPolicy.isLocked(
            vmIsLocked: false, mustAuthenticateOnOpen: false, requireTouchIDOnOpen: false))
    }

    func testVMLockedAloneLocksThePopover() {
        XCTAssertTrue(PopoverLockPolicy.isLocked(
            vmIsLocked: true, mustAuthenticateOnOpen: false, requireTouchIDOnOpen: false),
            "a locked panel VM (panic / Lock Now) must lock the popover feed too")
    }

    func testMustAuthenticateOnOpenAloneLocksThePopover() {
        XCTAssertTrue(PopoverLockPolicy.isLocked(
            vmIsLocked: false, mustAuthenticateOnOpen: true, requireTouchIDOnOpen: false),
            "a pending re-auth (panic before the panel was ever built) must lock the popover")
    }

    func testRequireTouchIDOnOpenAloneLocksThePopover() {
        XCTAssertTrue(PopoverLockPolicy.isLocked(
            vmIsLocked: false, mustAuthenticateOnOpen: false, requireTouchIDOnOpen: true),
            "requireTouchIDOnOpen is the raw setting, not a per-session flag: it locks the " +
            "popover even right after an authed panel session, since openPanel re-locks every open")
    }

    // The full 2^3 truth table: this is an OR of three independent facts, so every
    // combination with at least one true fact must lock, and only all-false stays unlocked.
    func testEveryNonEmptyCombinationLocksThePopover() {
        let bools = [false, true]
        for vm in bools {
            for mustAuth in bools {
                for touchID in bools {
                    let expected = vm || mustAuth || touchID
                    XCTAssertEqual(
                        PopoverLockPolicy.isLocked(
                            vmIsLocked: vm, mustAuthenticateOnOpen: mustAuth, requireTouchIDOnOpen: touchID),
                        expected,
                        "vm=\(vm) mustAuth=\(mustAuth) touchID=\(touchID) must OR to \(expected)")
                }
            }
        }
    }

    // MARK: - recentFetchLimit: locked -> 0 (LIMIT 0, zero decrypts), else pass through

    func testLockedLimitIsAlwaysZeroRegardlessOfConfigured() {
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, configured: 5), 0)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, configured: 25), 0,
                       "locked collapses even the maximum configured count to zero")
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, configured: 0), 0)
    }

    func testUnlockedLimitPassesConfiguredThrough() {
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, configured: 5), 5)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, configured: 25), 25)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, configured: 0), 0,
                       "an unlocked popover with the recent list hidden (0) still passes 0 through")
    }
}
