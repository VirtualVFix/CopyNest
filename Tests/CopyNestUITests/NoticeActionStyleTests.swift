// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
@testable import CopyNestCore
@testable import CopyNestUI

/// ui-18: the data-driven notice action loop reads two pure decisions the SwiftUI body renders:
/// `noticeActionStyle(for:)` maps the feature-15 `NoticeActionRole` to a visual treatment, and
/// `NoticeSurfaceDensity.truncatesLabels` decides whether a compact surface truncates a label.
/// Both are headless seams (the mirror of `maskedDisplay -> RowDisplayText`), so the role->button
/// styling and the truncation rule are unit-pinned here; the on-screen render + hover tooltip are
/// the user's live pass.
final class NoticeActionStyleTests: XCTestCase {

    // 1. The recommended/affirmative action gets the prominent (default-button) treatment.
    func testPrimaryMapsToProminent() {
        XCTAssertEqual(noticeActionStyle(for: .primary), .prominent)
    }

    // 2. A normal secondary action gets the bordered treatment.
    func testStandardMapsToBordered() {
        XCTAssertEqual(noticeActionStyle(for: .standard), .bordered)
    }

    // 3. "Don't show again" / "Turn off folder watching" get the heavier destructive treatment.
    func testDestructiveMapsToDestructive() {
        XCTAssertEqual(noticeActionStyle(for: .destructive), .destructive)
    }

    // 4. "Later" gets the de-emphasized treatment so a snooze never reads as the primary move.
    func testCancelMapsToDeemphasized() {
        XCTAssertEqual(noticeActionStyle(for: .cancel), .deemphasized)
    }

    // 5. The truncation decision: a compact surface truncates (and shows the tooltip); the popover
    // card renders the full label. This is the exact property `NoticeActionButtons.label(for:)` now
    // calls, so a future flip of either case is caught here.
    func testCompactDensityTruncates() {
        XCTAssertTrue(NoticeSurfaceDensity.compact.truncatesLabels, "compact truncates")
        XCTAssertFalse(NoticeSurfaceDensity.popover.truncatesLabels, "the popover shows full labels")
    }

    // 5b. The density actually threaded into the views routes to the same truncation decision the
    // render path applies, and the per-surface defaults preserve behavior: the panel banner stays
    // compact (truncating) while the popover card stays full. Pins the wiring, not just the enum.
    @MainActor func testViewDensityRoutesToTruncationDecision() {
        let notice = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        let noop: (NoticeAction, UserNotice) -> Void = { _, _ in }

        let compactButtons = NoticeActionButtons(notice: notice, density: .compact, onAction: noop)
        XCTAssertTrue(compactButtons.density.truncatesLabels, "compact buttons truncate")
        let popoverButtons = NoticeActionButtons(notice: notice, density: .popover, onAction: noop)
        XCTAssertFalse(popoverButtons.density.truncatesLabels, "popover buttons show full labels")

        // Defaults: the slim panel banner truncates; the popover card / inbox entry does not.
        let banner = NoticeBanner(notice: notice, onAction: noop)
        XCTAssertTrue(banner.density.truncatesLabels, "the panel banner defaults to compact")
        let card = UserNoticeView(notice: notice, onAction: noop)
        XCTAssertFalse(card.density.truncatesLabels, "the popover card defaults to full labels")
    }

    // 6. Every role maps to a style, and the four roles map to four DISTINCT styles (no role is
    // left unstyled and none collapses into another, so Later/destructive/primary stay visually
    // separable). Defends the loop against a future role with no style.
    func testEveryActionRoleHasADistinctStyle() {
        let roles: [NoticeActionRole] = [.primary, .standard, .destructive, .cancel]
        let styles = roles.map(noticeActionStyle(for:))
        XCTAssertEqual(Set(styles).count, roles.count, "each role maps to a distinct style")
    }

    // 7. Every action descriptor across every notice kind carries a role `noticeActionStyle` can
    // render, so the data-driven ForEach can never hit a descriptor with no button style. This is
    // the UI-side twin of the Core "every kind declares actions" pin.
    func testEveryActionDescriptorHasARenderableRole() {
        for kind in NoticeKind.allCases {
            let notice = Self.representativeNotice(for: kind)
            for descriptor in notice.actions {
                // The call is total over NoticeActionRole; this asserts it produces a concrete
                // style for every descriptor the loop will render (no trap, no default gap).
                _ = noticeActionStyle(for: descriptor.role)
            }
        }
    }

    private static func representativeNotice(for kind: NoticeKind) -> UserNotice {
        switch kind {
        case .oversizedImageSkipped:
            return .oversizedImage(limitBytes: 10 * 1024 * 1024)
        case .clipboardCaptureFailed:
            return .captureFailed(reason: .unreadable)
        case .watchedFolderAccessLost:
            return .watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        case .clipboardAccessNeeded:
            return .clipboardAccessNeeded()
        case .screenRecordingNeeded:
            return .screenRecordingNeeded()
        case .settingsReset:
            return .settingsReset()
        case .oversizedTextSkipped:
            return .oversizedText(limitBytes: 64)
        case .decryptFailure:
            return .decryptFailure(count: 1)
        case .secureEnclaveFallback:
            return .secureEnclaveFallback()
        }
    }
}
#endif
