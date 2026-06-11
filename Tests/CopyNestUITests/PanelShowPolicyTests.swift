// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore
@testable import CopyNestUI

/// The ⌥⌘V / menu matrix. The point these lock: EVERY invocation re-targets the paste
/// (rememberPasteTarget first) and EVERY visible invocation re-raises the window. The
/// paste-target regression (paste landing in the wrong app) came from remembering only on
/// the first open; the raise regression (a visible strip not coming to front) came from the
/// strip branch only resizing.
final class PanelShowPolicyTests: XCTestCase {
    func testClosedOpensFromClosed() {
        XCTAssertEqual(
            PanelShowPolicy.steps(isVisible: false, mode: .full),
            [.rememberPasteTarget, .openFromClosed]
        )
        // Mode is irrelevant when closed: openPanel re-derives it from settings.
        XCTAssertEqual(
            PanelShowPolicy.steps(isVisible: false, mode: .strip),
            [.rememberPasteTarget, .openFromClosed]
        )
    }

    func testVisibleStripExpandsAndRaises() {
        XCTAssertEqual(
            PanelShowPolicy.steps(isVisible: true, mode: .strip),
            [.rememberPasteTarget, .expandToFull, .raise]
        )
    }

    func testVisibleFullReRaises() {
        XCTAssertEqual(
            PanelShowPolicy.steps(isVisible: true, mode: .full),
            [.rememberPasteTarget, .raise]
        )
    }

    func testEveryBranchRemembersPasteTargetFirst() {
        for visible in [true, false] {
            for mode in [PanelDisplayMode.strip, .full] {
                XCTAssertEqual(
                    PanelShowPolicy.steps(isVisible: visible, mode: mode).first,
                    .rememberPasteTarget,
                    "paste target must be snapshotted before the window takes key on every show"
                )
            }
        }
    }

    // MARK: - Arrow navigation axis (↑/↓ full list, ←/→ quick strip)

    func testFullListNavigatesWithUpDown() {
        XCTAssertEqual(ArrowNavigation.selectionOffset(keyCode: 126, mode: .full), -1) // ↑
        XCTAssertEqual(ArrowNavigation.selectionOffset(keyCode: 125, mode: .full), 1)  // ↓
        // Left/right are not the full-list axis.
        XCTAssertNil(ArrowNavigation.selectionOffset(keyCode: 123, mode: .full))       // ←
        XCTAssertNil(ArrowNavigation.selectionOffset(keyCode: 124, mode: .full))       // →
    }

    func testStripNavigatesWithLeftRight() {
        XCTAssertEqual(ArrowNavigation.selectionOffset(keyCode: 123, mode: .strip), -1) // ←
        XCTAssertEqual(ArrowNavigation.selectionOffset(keyCode: 124, mode: .strip), 1)  // →
        // Up/down are not the strip axis.
        XCTAssertNil(ArrowNavigation.selectionOffset(keyCode: 126, mode: .strip))       // ↑
        XCTAssertNil(ArrowNavigation.selectionOffset(keyCode: 125, mode: .strip))       // ↓
    }

    func testNonArrowKeyHasNoOffset() {
        XCTAssertNil(ArrowNavigation.selectionOffset(keyCode: 36, mode: .full))  // ↩
        XCTAssertNil(ArrowNavigation.selectionOffset(keyCode: 36, mode: .strip))
    }
}
