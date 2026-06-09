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
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in }
    ) throws -> HistoryPanelViewModel {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        return HistoryPanelViewModel(query: query, settings: settings, onSettingsChange: onSettingsChange)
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
}
#endif
