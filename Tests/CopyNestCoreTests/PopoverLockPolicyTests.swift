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

    // MARK: - recentFetchLimit: locked OR not-visible -> 0 (LIMIT 0, zero decrypts), else pass through

    // fix-11 D9: the re-feed on every capture (visible or not) made a close-only wipe theater --
    // a closed popover kept getting fresh decrypted previews it never rendered. The fetch now
    // also collapses to 0 while the popover isn't VISIBLE, so a capture landing while nobody is
    // looking at the popover never decrypts previews for it.

    func testLockedLimitIsAlwaysZeroRegardlessOfConfiguredOrVisibility() {
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, popoverVisible: true, configured: 5), 0)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, popoverVisible: false, configured: 25), 0,
                       "locked collapses even the maximum configured count to zero")
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, popoverVisible: true, configured: 0), 0)
    }

    func testUnlockedAndVisibleLimitPassesConfiguredThrough() {
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: 5), 5)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: 25), 25)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: 0), 0,
                       "an unlocked, visible popover with the recent list hidden (0) still passes 0 through")
    }

    func testUnlockedButNotVisibleLimitIsZero() {
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: false, configured: 5), 0,
                       "a closed popover receives an empty fetch on every feed, even while unlocked")
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: false, configured: 25), 0)
    }

    // fix-11 D9: the collapse to 0 is not defeated by an absurd configured count -- a huge (or
    // negative) menuRecentItemCount still yields 0 while locked or invisible, so no oversized fetch
    // can leak decrypts for a surface nobody can see. When unlocked AND visible the pure predicate
    // passes a non-negative raw value through unchanged; a negative one is floored to 0 (fix-11
    // review MINOR 5 -- corrected from an earlier version of this comment that claimed "the SQL
    // LIMIT layer bounds it": SQLite actually treats a negative LIMIT as UNLIMITED, not zero, so
    // that claim was false. The real guard against an out-of-range value is the `AppSettings`
    // decode clamp on `menuRecentItemCount`; this floor is defense in depth on top of it).
    func testRecentFetchLimitCollapsesAbsurdConfiguredWhenLockedOrInvisible() {
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, popoverVisible: true, configured: .max), 0)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: false, configured: .max), 0)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: true, popoverVisible: false, configured: -5), 0)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: .max), .max,
                       "unlocked+visible passes a non-negative raw value through unchanged")
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: -5), 0,
                       "unlocked+visible still floors a negative configured value to 0, defense in depth")
    }

    // fix-11 review MINOR 5: the comment above used to justify the passthrough for a negative
    // `configured` by saying "the SQL LIMIT layer bounds it" -- that's false. GRDB/SQLite treats a
    // negative `LIMIT` as UNLIMITED, not zero and not an error, so an unclamped negative reaching
    // `HistoryQuery.recent`'s `LIMIT ?` would fetch (and decrypt) every row. The REAL guard against
    // that today is `AppSettings`'s decode clamp (`menuRecentItemRange`, 0...25) on
    // `menuRecentItemCount`, the only production source of `configured`. This defensive floor is
    // belt-and-braces for any future caller that reaches `recentFetchLimit` with a raw value that
    // skipped that clamp.
    func testRecentFetchLimitFloorsNegativeConfiguredEvenWhenUnlockedAndVisible() {
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: -5), 0,
                       "a negative configured value is floored to 0, defense in depth against SQLite's " +
                       "own negative-LIMIT-means-unlimited semantics")
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: -1), 0)
        XCTAssertEqual(PopoverLockPolicy.recentFetchLimit(isLocked: false, popoverVisible: true, configured: Int.min), 0)
    }

    // The full 2×2×N matrix: locked wins over visible, visible is required when unlocked, and
    // only the locked=false/visible=true cell ever passes `configured` through unchanged.
    func testRecentFetchLimitVisibilityMatrix() {
        let bools = [false, true]
        let configured = 7
        for isLocked in bools {
            for popoverVisible in bools {
                let expected = (isLocked || !popoverVisible) ? 0 : configured
                XCTAssertEqual(
                    PopoverLockPolicy.recentFetchLimit(isLocked: isLocked, popoverVisible: popoverVisible, configured: configured),
                    expected,
                    "isLocked=\(isLocked) popoverVisible=\(popoverVisible) must yield \(expected)")
            }
        }
    }
}
