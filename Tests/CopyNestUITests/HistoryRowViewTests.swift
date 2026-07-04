// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
@testable import CopyNestUI

/// fix-09 #2: the reveal eye and the Move-to-Secure button must occupy the SAME leading
/// slot (mutually exclusive), so the cluster never grows or shifts as a row's secret shape
/// changes. `inlineActionOrder` is the pure ordering `inlineActionCluster` renders from,
/// pulled out so the "no position jump" contract is unit-tested without a view inspector.
final class HistoryRowViewTests: XCTestCase {
    func testSecretShapedRowLeadsWithReveal() {
        let order = HistoryRowView.inlineActionOrder(isSecretShaped: true, revealed: false, pinned: false)
        XCTAssertEqual(order, [.reveal(revealed: false), .paste, .pin(pinned: false), .delete])
    }

    func testPlainRowLeadsWithMoveToSecureInTheSameSlot() {
        let order = HistoryRowView.inlineActionOrder(isSecretShaped: false, revealed: false, pinned: false)
        XCTAssertEqual(order, [.moveToSecure, .paste, .pin(pinned: false), .delete])
    }

    func testLeadingSlotIsMutuallyExclusive() {
        let secretOrder = HistoryRowView.inlineActionOrder(isSecretShaped: true, revealed: false, pinned: false)
        let plainOrder = HistoryRowView.inlineActionOrder(isSecretShaped: false, revealed: false, pinned: false)
        XCTAssertEqual(secretOrder.count, plainOrder.count, "both shapes render the same number of actions")
        XCTAssertEqual(secretOrder.first, .reveal(revealed: false))
        XCTAssertEqual(plainOrder.first, .moveToSecure)
        XCTAssertNotEqual(secretOrder.first, plainOrder.first, "the leading slot never shows both at once")
    }

    func testRevealedRowShowsHideInTheSameSlot() {
        let order = HistoryRowView.inlineActionOrder(isSecretShaped: true, revealed: true, pinned: false)
        XCTAssertEqual(order.first, .reveal(revealed: true))
    }

    func testPastePinDeleteOrderIsFixedRegardlessOfSecretShape() {
        for isSecretShaped in [true, false] {
            let order = HistoryRowView.inlineActionOrder(isSecretShaped: isSecretShaped, revealed: false, pinned: true)
            XCTAssertEqual(Array(order.dropFirst()), [.paste, .pin(pinned: true), .delete],
                           "Paste, Pin, Delete always follow the leading slot, in that order")
        }
    }
}
#endif
