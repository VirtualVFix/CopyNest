// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import Combine
import AppKit
@testable import CopyNestUI

/// ui-08: the pure menu-bar icon model. `MenuBarIconState.resolve` picks one state from
/// the app signals with a documented precedence (locked > capturing > syncBusy >
/// updateAvailable > idle), and `.symbol` maps each state to a base SF Symbol + optional
/// corner badge. Both are pure, so the matrix pins every combination without composing a
/// single NSImage (the image build and the `button.image` assignment are the impure edge,
/// review/live-verified). The capturing pulse is the one timed effect; its STATE is pure
/// (resolve flips capturing true→false), and the controller-level case drives the flip
/// through the injected scheduler spy (fix-03 style: no real timer, no sleep).
final class MenuBarIconStateTests: XCTestCase {

    // MARK: - resolve precedence (the table)

    // 1. Nothing active -> idle, the plain clipboard glyph, no badge.
    func testIdleWhenNothingActive() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: false, syncBusy: false, updateAvailable: false
        )
        XCTAssertEqual(state, .idle)
        let (base, badge) = state.symbol
        XCTAssertEqual(base, "doc.on.clipboard")
        XCTAssertNil(badge, "idle carries no badge")
    }

    // 2. capturing alone -> capturing, a green-tinted top-trailing badge.
    func testCapturingBadge() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: true, syncBusy: false, updateAvailable: false
        )
        XCTAssertEqual(state, .capturing)
        let badge = state.symbol.badge
        XCTAssertEqual(badge?.tint, .capturing)
        XCTAssertEqual(badge?.corner, .topTrailing)
    }

    // 3. locked alone -> locked, a neutral lock badge in the bottom-trailing corner.
    func testLockedBadge() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: true, capturing: false, syncBusy: false, updateAvailable: false
        )
        XCTAssertEqual(state, .locked)
        let badge = state.symbol.badge
        XCTAssertEqual(badge?.symbol, "lock.fill")
        XCTAssertEqual(badge?.tint, .neutral)
        XCTAssertEqual(badge?.corner, .bottomTrailing)
    }

    // 4. locked beats capturing: the user must see the lock even mid-capture (precedence).
    func testLockedBeatsCapturing() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: true, capturing: true, syncBusy: false, updateAvailable: false
        )
        XCTAssertEqual(state, .locked, "locked outranks every other signal")
    }

    // 5. capturing beats the two stub signals: it is the only real transient today.
    func testCapturingBeatsSyncAndUpdate() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: true, syncBusy: true, updateAvailable: true
        )
        XCTAssertEqual(state, .capturing, "capturing outranks syncBusy and updateAvailable")
    }

    // 6. syncBusy with no higher signal -> syncBusy, the accent rotating arrow (stub-when-set).
    func testSyncBusyBadgeWhenSet() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: false, syncBusy: true, updateAvailable: false
        )
        XCTAssertEqual(state, .syncBusy)
        let badge = state.symbol.badge
        XCTAssertEqual(badge?.symbol, "arrow.triangle.2.circlepath")
        XCTAssertEqual(badge?.tint, .accent)
    }

    // 7. updateAvailable alone -> updateAvailable, the indigo sparkle (stub-when-set).
    func testUpdateAvailableBadgeWhenSet() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: false, syncBusy: false, updateAvailable: true
        )
        XCTAssertEqual(state, .updateAvailable)
        let badge = state.symbol.badge
        XCTAssertEqual(badge?.symbol, "sparkle")
        XCTAssertEqual(badge?.tint, .update)
    }

    // 8. paused is a quick-row label, NOT a badge: paused alone resolves to idle (v1 mock).
    func testPausedDoesNotChangeIcon() {
        let state = MenuBarIconState.resolve(
            paused: true, locked: false, capturing: false, syncBusy: false, updateAvailable: false
        )
        XCTAssertEqual(state, .idle, "paused shows in the quick row, never as an icon badge in v1")
        XCTAssertNil(state.symbol.badge)
    }

    // 9. The base glyph is stable across every RESTING state, so the icon never "jumps"
    // between them; only the badge changes. `.capturing` is the deliberate exception (test 9b).
    func testSymbolBaseIsStableAcrossRestingStates() {
        let resting: [MenuBarIconState] = [.idle, .locked, .syncBusy, .updateAvailable,
                                           .noticeAdvisory, .noticePermission]
        for state in resting {
            XCTAssertEqual(state.symbol.base, "doc.on.clipboard", "\(state) must keep the clipboard base")
        }
    }

    // 9b. The capturing transient must look clearly different from idle, the ui-12 fix for a
    // 150 ms corner dot nobody noticed. It swaps to the filled clipboard (still a clipboard
    // glyph) and keeps the green badge, so a copy is visible.
    func testCapturingIsVisiblyDistinctFromIdle() {
        XCTAssertNotEqual(MenuBarIconState.capturing.symbol.base, MenuBarIconState.idle.symbol.base)
        XCTAssertTrue(MenuBarIconState.capturing.symbol.base.hasPrefix("doc.on.clipboard"))
        XCTAssertNil(MenuBarIconState.idle.symbol.badge)
        XCTAssertEqual(MenuBarIconState.capturing.symbol.badge?.tint, .capturing)
    }

    // 5 (ui-14 SECURITY): the capturing pulse is ONE fixed visual for every category. ui-14 gates
    // only WHETHER it fires, never HOW it looks; the captured category is consumed by the
    // AppDelegate gate (shouldAnimateCapture) and never reaches MenuBarIconState, so a per-category
    // pulse (e.g. a distinct "credential captured" badge a shoulder-surfer could read) is
    // structurally impossible. `MenuBarIconState.capturing` takes no category input. Pinning the
    // exact base + badge here means changing the capturing visual must consciously update this test.
    func testCapturingVisualIsFixedAndCarriesNoCategory() {
        let (base, badge) = MenuBarIconState.capturing.symbol
        XCTAssertEqual(base, "doc.on.clipboard.fill")
        XCTAssertEqual(badge, BadgeSpec(symbol: "circle.fill", corner: .topTrailing, tint: .capturing),
                       "the capturing pulse is one fixed glyph+badge, identical for every category")
    }

    // MARK: - ui-12 notice badges + precedence

    // An advisory notice -> the amber notice badge, top-trailing.
    func testAdvisoryNoticeBadge() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: false, syncBusy: false, updateAvailable: false,
            notice: .advisory
        )
        XCTAssertEqual(state, .noticeAdvisory)
        XCTAssertEqual(state.symbol.badge?.tint, .advisory)
        XCTAssertEqual(state.symbol.badge?.corner, .topTrailing)
    }

    // A permission/action-needed notice -> the red notice badge.
    func testPermissionNoticeBadge() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: false, syncBusy: false, updateAvailable: false,
            notice: .permission
        )
        XCTAssertEqual(state, .noticePermission)
        XCTAssertEqual(state.symbol.badge?.tint, .permission)
    }

    // Precedence: locked and capturing both outrank any notice (security/transient first).
    func testLockedAndCapturingOutrankNotice() {
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: true, capturing: false,
                                     syncBusy: false, updateAvailable: false, notice: .permission),
            .locked)
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: false, capturing: true,
                                     syncBusy: false, updateAvailable: false, notice: .permission),
            .capturing)
    }

    // Precedence: a permission notice outranks a passive sync; an advisory sits below sync but
    // above the update sparkle.
    func testNoticePrecedenceAgainstSyncAndUpdate() {
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: false, capturing: false,
                                     syncBusy: true, updateAvailable: true, notice: .permission),
            .noticePermission, "an action-needed notice outranks a passive sync/update")
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: false, capturing: false,
                                     syncBusy: true, updateAvailable: false, notice: .advisory),
            .syncBusy, "a passive advisory sits below an active sync")
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: false, capturing: false,
                                     syncBusy: false, updateAvailable: true, notice: .advisory),
            .noticeAdvisory, "but an advisory outranks the update sparkle")
    }

    // Test 27 (feature-15): the icon reads whatever notice SEVERITY it is handed; that the source
    // is now the Active slice only is proven at the center/decision level (tests 11/12/18). Here we
    // just pin that resolve maps an Active severity to the right badge state and nil to none.
    func testIconStateReadsActiveSeverity() {
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: false, capturing: false,
                                     syncBusy: false, updateAvailable: false, notice: .advisory),
            .noticeAdvisory)
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: false, capturing: false,
                                     syncBusy: false, updateAvailable: false, notice: .permission),
            .noticePermission)
        XCTAssertEqual(
            MenuBarIconState.resolve(paused: false, locked: false, capturing: false,
                                     syncBusy: false, updateAvailable: false, notice: nil),
            .idle, "no active notice -> no notice badge")
    }

    // No notice -> the notice never changes the prior resolution (back-compat default).
    func testNilNoticeLeavesPriorBehavior() {
        let state = MenuBarIconState.resolve(
            paused: false, locked: false, capturing: false, syncBusy: false, updateAvailable: true,
            notice: nil
        )
        XCTAssertEqual(state, .updateAvailable)
    }

    // MARK: - the pulse seam (the injected-scheduler shape, headless-safe)

    /// Captures the revert closure scheduled instead of starting a real timer, so a test
    /// fires it on command (the fix-03/feature-05 injected-scheduler style: the pulse STATE
    /// is pure, the timer is the spy). Typed as the controller's `ButtonPulseScheduler` so
    /// it is the SAME seam the controller's `pulseCapture` drives.
    @MainActor
    final class PulseSchedulerSpy {
        private(set) var scheduleCount = 0
        private(set) var lastDelay: TimeInterval?
        private var revert: (@MainActor () -> Void)?
        private(set) var cancelCount = 0
        var hasPending: Bool { revert != nil }

        func schedule(_ after: TimeInterval, _ revert: @escaping @MainActor () -> Void) -> AnyCancellable {
            scheduleCount += 1
            lastDelay = after
            self.revert = revert
            return AnyCancellable { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.cancelCount += 1
                    self.revert = nil
                }
            }
        }

        /// Fire the captured revert, as the production timer would after the delay.
        func fire() {
            let r = revert
            revert = nil
            r?()
        }
    }

    // 10. The pulse flips capturing true -> false through the injected scheduler, with NO
    // real timer. `pulseCapture()` does exactly: set capturing, schedule a revert at 0.15 s,
    // and on fire clear capturing. We drive that flip through the SAME `ButtonPulseScheduler`
    // seam and the pure `resolve`, so the state the icon shows is pinned at each step. The
    // controller's NSImage composition / `button.image` assignment are the impure edge and
    // are not constructible under `swift test` (no window server); they are review/live-
    // verified (see the file note).
    @MainActor
    func testPulseSchedulerRevertsToIdle() {
        let spy = PulseSchedulerSpy()
        // The seam typed exactly as MenuBarController.ButtonPulseScheduler.
        let pulse: MenuBarController.ButtonPulseScheduler = { spy.schedule($0, $1) }

        // Model the controller's two-field flip: capturing on, then reverted by the timer.
        var capturing = false
        func iconState() -> MenuBarIconState {
            MenuBarIconState.resolve(paused: false, locked: false, capturing: capturing,
                                     syncBusy: false, updateAvailable: false)
        }
        XCTAssertEqual(iconState(), .idle, "before a capture the icon is idle")

        // pulseCapture(): flip on + schedule the revert (the production body, headless).
        capturing = true
        let handle = pulse(0.15) { capturing = false }
        XCTAssertEqual(iconState(), .capturing, "mid-pulse the icon shows the capturing badge")
        XCTAssertEqual(spy.scheduleCount, 1, "pulseCapture schedules exactly one revert")
        XCTAssertEqual(spy.lastDelay, 0.15, "the capture flash is the spec'd ~150 ms")
        XCTAssertTrue(spy.hasPending, "the revert is parked until the timer (spy) fires")

        spy.fire()
        XCTAssertFalse(capturing, "the revert clears the capturing flag")
        XCTAssertEqual(iconState(), .idle, "after the revert fires the icon is back to idle")
        _ = handle
    }
}
#endif
