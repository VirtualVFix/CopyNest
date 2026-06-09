// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
import GRDB
import CryptoKit
@testable import CopyNestCore
@testable import CopyNestUI

@MainActor
final class HistoryPanelViewModelTests: XCTestCase {
    func testCategoryPrimaryTypeMapping() {
        XCTAssertNil(CategoryFilter.all.primaryType)
        XCTAssertEqual(CategoryFilter.text.primaryType, .text)
        XCTAssertEqual(CategoryFilter.credential.primaryType, .credential)
    }

    func testCategoryLabels() {
        XCTAssertEqual(CategoryFilter.all.label, "All")
        XCTAssertEqual(CategoryFilter.credential.label, "Secrets")
    }

    private func makeViewModel(
        settings: AppSettings = .default,
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in },
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in }
    ) throws -> HistoryPanelViewModel {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        return HistoryPanelViewModel(query: query, settings: settings, onSettingsChange: onSettingsChange, onPaste: onPaste)
    }

    // setSettings is what the panel's view-options popover calls. It must update the
    // published value (so the open panel re-renders) AND propagate to the app (so the
    // change persists and the Settings window reflects it) -- the "stay in sync" contract.
    func testSetSettingsUpdatesPublishedValueAndPropagates() throws {
        var propagated: AppSettings?
        let vm = try makeViewModel(onSettingsChange: { propagated = $0 })

        var changed = AppSettings.default
        changed.rowDensity = .compact
        changed.previewPaneEnabled = false
        vm.setSettings(changed)

        XCTAssertEqual(vm.settings.rowDensity, .compact)
        XCTAssertFalse(vm.settings.previewPaneEnabled)
        XCTAssertEqual(propagated?.rowDensity, .compact)
        XCTAssertEqual(propagated?.previewPaneEnabled, false)
    }

    // A direct assignment (the path AppDelegate uses to push a Settings-window change
    // into the open panel) must NOT loop back through onSettingsChange.
    func testDirectSettingsAssignmentDoesNotPropagate() throws {
        var callbackFired = false
        let vm = try makeViewModel(onSettingsChange: { _ in callbackFired = true })

        vm.settings.rowDensity = .rich

        XCTAssertEqual(vm.settings.rowDensity, .rich)
        XCTAssertFalse(callbackFired)
    }

    // infra-02: ↩ pastes the selected row; ⌥↩ passes asPlainText through.
    func testPasteSelectedInvokesCallbackWithSelectionAndMode() throws {
        var captured: (UUID, Bool)?
        let vm = try makeViewModel(onPaste: { captured = ($0, $1) })
        let id = UUID()
        vm.selectedID = id

        vm.pasteSelected(asPlainText: true)

        XCTAssertEqual(captured?.0, id)
        XCTAssertEqual(captured?.1, true)
    }

    func testPasteSelectedIsNoOpWithoutSelection() throws {
        var fired = false
        let vm = try makeViewModel(onPaste: { _, _ in fired = true })
        vm.selectedID = nil

        vm.pasteSelected(asPlainText: false)

        XCTAssertFalse(fired)
    }

    // paste(rowID:) (used by ui-02 quick numbers) ignores an id not in the visible list.
    func testPasteRowIDIgnoresUnknownID() throws {
        var fired = false
        let vm = try makeViewModel(onPaste: { _, _ in fired = true })

        vm.paste(rowID: UUID(), asPlainText: false) // rows is empty

        XCTAssertFalse(fired)
    }

    private func makeRow() -> HistoryRow {
        HistoryRow(
            id: UUID(), primaryType: .text, sourceBundleID: nil, sourceAppName: nil,
            capturedAt: Date(), expiresAt: nil, pinned: false, redacted: false,
            byteSize: 0, preview: "x", labels: []
        )
    }

    // ui-02: the quick-number keys map a 0-based index to the Nth visible row.
    func testPasteRowAtIndexPastesThatRow() throws {
        var captured: UUID?
        let vm = try makeViewModel(onPaste: { id, _ in captured = id })
        let r0 = makeRow(); let r1 = makeRow()
        vm.rows = [r0, r1]

        vm.pasteRow(at: 1, asPlainText: false)

        XCTAssertEqual(captured, r1.id)
    }

    func testPasteRowAtOutOfRangeIsNoOp() throws {
        var fired = false
        let vm = try makeViewModel(onPaste: { _, _ in fired = true })
        vm.rows = [makeRow()]

        vm.pasteRow(at: 5, asPlainText: false)

        XCTAssertFalse(fired)
    }
}
#endif
