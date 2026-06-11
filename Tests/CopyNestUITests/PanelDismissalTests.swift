// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import AppKit
import SwiftUI
@testable import CopyNestCore
@testable import CopyNestUI

/// The panel closes on click-away (resignKey) but must NOT close when its own view-options
/// popover takes key. `keyWindowBelongsToPanel` is the gate; `ancestryContains` is its pure
/// core, locked here with a fake node tree (real `addChildWindow` segfaults under
/// `swift test`). The construction test locks the window flags whose drift caused the
/// "panel ghosts in with Settings" bug (hidesOnDeactivate) and the keyboard-focus behavior
/// (nonactivatingPanel).
@MainActor
final class PanelDismissalTests: XCTestCase {
    /// Stand-in for an NSWindow's parent linkage so the ancestry walk tests without AppKit.
    private final class Node {
        var parent: Node?
    }

    private func ancestryContains(_ target: Node, from start: Node?) -> Bool {
        PanelWindow.ancestryContains(target, from: start) { $0.parent }
    }

    func testStartIsTargetItself() {
        let panel = Node()
        XCTAssertTrue(ancestryContains(panel, from: panel))
    }

    func testDirectChildBelongsToPanel() {
        let panel = Node()
        let child = Node()
        child.parent = panel
        XCTAssertTrue(ancestryContains(panel, from: child),
                      "the view-options popover opens as a child window; it must not dismiss the panel")
    }

    func testGrandchildBelongsToPanel() {
        let panel = Node()
        let child = Node()
        let grandchild = Node()
        child.parent = panel
        grandchild.parent = child
        XCTAssertTrue(ancestryContains(panel, from: grandchild))
    }

    func testUnrelatedNodeDoesNotBelong() {
        let panel = Node()
        let other = Node()
        XCTAssertFalse(ancestryContains(panel, from: other),
                       "clicking another window is a click-away and must close the panel")
    }

    func testNilStartDoesNotBelong() {
        let panel = Node()
        XCTAssertFalse(ancestryContains(panel, from: nil))
    }

    func testPanelWindowFlagsLockTheGhostingFix() {
        let panel = PanelWindow(rootView: EmptyTestView())
        addTeardownBlock { panel.close() }
        XCTAssertFalse(panel.hidesOnDeactivate,
                       "hidesOnDeactivate must stay off: it ghosted the panel in with Settings")
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel),
                      "the panel must not activate the app, so the previous app keeps focus for paste")
        let expected: NSWindow.SharingType = ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none
        XCTAssertEqual(panel.sharingType, expected, "capture protection must follow ScreenCapturePolicy")
    }
}

private struct EmptyTestView: View {
    var body: some View { Color.clear.frame(width: 10, height: 10) }
}
#endif
