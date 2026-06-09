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
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in },
        onClose: @escaping () -> Void = {},
        onPin: @escaping (UUID) -> Void = { _ in },
        onDelete: @escaping (UUID) -> Void = { _ in }
    ) throws -> HistoryPanelViewModel {
        try makeViewModelWithStore(
            settings: settings,
            onSettingsChange: onSettingsChange,
            onPaste: onPaste,
            onClose: onClose,
            onPin: onPin,
            onDelete: onDelete
        ).vm
    }

    /// Like `makeViewModel`, but also hands back the SAME in-memory `ClipStore` and
    /// `HistoryQuery` the view model reads from, so a test can insert/delete/setPinned
    /// real rows and then `await vm.reload()` to observe the effect (cases 7-9).
    private func makeViewModelWithStore(
        settings: AppSettings = .default,
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in },
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in },
        onClose: @escaping () -> Void = {},
        onPin: @escaping (UUID) -> Void = { _ in },
        onDelete: @escaping (UUID) -> Void = { _ in }
    ) throws -> (vm: HistoryPanelViewModel, store: ClipStore, query: HistoryQuery, crypto: CryptoBox) {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(
            query: query,
            settings: settings,
            onClose: onClose,
            onSettingsChange: onSettingsChange,
            onPaste: onPaste,
            onPin: onPin,
            onDelete: onDelete
        )
        return (vm, store, query, crypto)
    }

    /// Inserts a single plain-text item into the store, mirroring the shape of
    /// `ClipStoreTestCase.insertTextItem` (which lives in the Core test target and
    /// isn't importable here). `content_hash` is UNIQUE, so each call gets a distinct
    /// random hash; otherwise INSERT OR REPLACE would collapse rows. Returns the id.
    @discardableResult
    private func insertTextItem(
        _ text: String,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .text,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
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

    // MARK: - ui-03: inline actions + paste-on-select

    // 1. The Pin button reaches the app with the right row id, exactly once.
    func testTogglePinInvokesOnPinWithRowID() throws {
        var captured: [UUID] = []
        let vm = try makeViewModel(onPin: { captured.append($0) })
        let id = UUID()

        vm.togglePin(rowID: id)

        XCTAssertEqual(captured, [id])
    }

    // 2. The Delete button reaches the app with the right row id, exactly once.
    func testDeleteInvokesOnDeleteWithRowID() throws {
        var captured: [UUID] = []
        let vm = try makeViewModel(onDelete: { captured.append($0) })
        let id = UUID()

        vm.delete(rowID: id)

        XCTAssertEqual(captured, [id])
    }

    // 3. Inline Paste uses the secure onPaste path (not a new one), passing the mode.
    func testInlinePasteRoutesThroughOnPaste() throws {
        var captured: (UUID, Bool)?
        let vm = try makeViewModel(onPaste: { captured = ($0, $1) })
        let id = UUID()

        vm.pasteRow(id: id, asPlainText: false)

        XCTAssertEqual(captured?.0, id)
        XCTAssertEqual(captured?.1, false)
    }

    // 4. Pin/Delete are exceptions: they never paste and never close the panel.
    func testTogglePinAndDeleteDoNotPasteOrClose() throws {
        var pasted = false
        var closed = false
        let vm = try makeViewModel(
            onPaste: { _, _ in pasted = true },
            onClose: { closed = true }
        )

        vm.togglePin(rowID: UUID())
        vm.delete(rowID: UUID())

        XCTAssertFalse(pasted)
        XCTAssertFalse(closed)
    }

    // 5. The body-tap decision matrix: paste only when paste-on-select is ON and the
    // preview pane is OFF; the other three combinations select.
    func testTapActionPastesOnlyWhenPasteOnSelectAndPreviewOff() throws {
        func action(pasteOnSelect: Bool, previewPaneEnabled: Bool) throws -> RowTapAction {
            var settings = AppSettings.default
            settings.pasteOnSelect = pasteOnSelect
            settings.previewPaneEnabled = previewPaneEnabled
            return try makeViewModel(settings: settings).tapAction()
        }

        XCTAssertEqual(try action(pasteOnSelect: true, previewPaneEnabled: false), .paste)
        XCTAssertEqual(try action(pasteOnSelect: true, previewPaneEnabled: true), .select)
        XCTAssertEqual(try action(pasteOnSelect: false, previewPaneEnabled: false), .select)
        XCTAssertEqual(try action(pasteOnSelect: false, previewPaneEnabled: true), .select)
    }

    // 6. The shipped defaults (paste-on-select off, preview pane on) select.
    func testTapActionDefaultsToSelect() throws {
        let vm = try makeViewModel(settings: .default)
        XCTAssertEqual(vm.tapAction(), .select)
    }

    // 7. After a real delete + reload over the in-memory store, the deleted row is gone
    // and the selection repoints to a surviving row (refilter falls back to .first).
    func testSelectionRepointsToFirstAfterDelete() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        try await insertTextItem("alpha", into: store, crypto: crypto)
        let middle = try await insertTextItem("bravo", into: store, crypto: crypto)
        try await insertTextItem("charlie", into: store, crypto: crypto)

        await vm.reload()
        vm.select(middle)
        XCTAssertEqual(vm.selectedID, middle)

        try await store.delete(id: middle)
        await vm.reload()

        XCTAssertEqual(vm.rows.count, 2)
        XCTAssertFalse(vm.rows.contains { $0.id == middle })
        XCTAssertNotNil(vm.selectedID)
        XCTAssertEqual(vm.selectedID, vm.rows.first?.id)
        XCTAssertTrue(vm.rows.contains { $0.id == vm.selectedID })
    }

    // 8. Deleting the only row clears the list and the selection (no dangling id).
    func testSelectionNilAfterDeletingLastRow() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        let only = try await insertTextItem("lonely", into: store, crypto: crypto)

        await vm.reload()
        vm.select(only)
        XCTAssertEqual(vm.selectedID, only)

        try await store.delete(id: only)
        await vm.reload()

        XCTAssertTrue(vm.rows.isEmpty)
        XCTAssertNil(vm.selectedID)
    }

    // 9. (integration) The pin handler's read-then-negate round-trip: isPinned reflects
    // setPinned, and a missing row reads back nil.
    func testIsPinnedReflectsSetPinnedRoundTrip() async throws {
        let (_, store, query, crypto) = try makeViewModelWithStore()
        let id = try await insertTextItem("pin me", into: store, crypto: crypto)

        let initial = try await query.isPinned(id)
        XCTAssertEqual(initial, false)

        try await store.setPinned(true, id: id)
        let afterPin = try await query.isPinned(id)
        XCTAssertEqual(afterPin, true)

        try await store.setPinned(false, id: id)
        let afterUnpin = try await query.isPinned(id)
        XCTAssertEqual(afterUnpin, false)

        let missing = try await query.isPinned(UUID())
        XCTAssertNil(missing)
    }
}
#endif
