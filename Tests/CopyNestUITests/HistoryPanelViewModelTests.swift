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

    // MARK: - ui-18: notice banners (slice mapping + per-notice dispatch)

    // The panel renders one banner per LISTED notice, so the VM exposes the whole slice it is fed
    // (ui-12's single `notice` is gone). The AppDelegate observer writes `listedNotices` from the
    // center's Listed slice; this pins the VM seam the banners loop over.
    func testListedNoticesReflectsTheFedSlice() throws {
        let vm = try makeViewModel()
        let a = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        let b = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        vm.listedNotices = [a, b]
        XCTAssertEqual(vm.listedNotices.map(\.id), [a.id, b.id],
                       "the VM exposes the listed slice it is fed, one banner per notice")
    }

    // Per-notice dispatch: a banner's action carries ITS OWN notice, not a single "current" winner.
    // Snoozing banner B must reach the handler with B's identity, never A's, so two listed notices
    // can't cross wires (the latent two-folders bug the old primaryListedNotice lookup had).
    func testPerNoticeActionDispatchesTheClickedNotice() throws {
        let vm = try makeViewModel()
        var dispatched: [(action: NoticeAction, id: String)] = []
        vm.onNoticeAction = { action, notice in dispatched.append((action, notice.id)) }
        let a = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        let b = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        vm.listedNotices = [a, b]

        vm.onNoticeAction?(.later, b)   // the gesture the banner fires for notice B

        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched.first?.action, .later)
        XCTAssertEqual(dispatched.first?.id, b.id, "the action carries the clicked notice's identity")
        XCTAssertNotEqual(dispatched.first?.id, a.id, "and never the other listed notice")
    }

    // A banner body tap opens the popover focused on THAT notice (no state change in the VM seam).
    func testNoticeOpenCarriesTheClickedNotice() throws {
        let vm = try makeViewModel()
        var opened: [String] = []
        vm.onNoticeOpen = { notice in opened.append(notice.id) }
        let a = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        vm.listedNotices = [a]

        vm.onNoticeOpen?(a)

        XCTAssertEqual(opened, [a.id], "opening a banner carries its notice id to the popover-focus handler")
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
        authGate: AuthGating? = nil,
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in },
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in },
        onClose: @escaping () -> Void = {},
        onPin: @escaping (UUID) -> Void = { _ in },
        onDelete: @escaping (UUID) -> Void = { _ in },
        onMoveToSecure: @escaping (UUID) -> Void = { _ in }
    ) throws -> (vm: HistoryPanelViewModel, store: ClipStore, query: HistoryQuery, crypto: CryptoBox) {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(
            query: query,
            settings: settings,
            authGate: authGate,
            onClose: onClose,
            onSettingsChange: onSettingsChange,
            onPaste: { id, asPlain, _ in onPaste(id, asPlain) },
            onPin: onPin,
            onDelete: onDelete,
            onMoveToSecure: onMoveToSecure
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
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: primaryType,
            redacted: redacted,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    /// Inserts an image item so a filter test has a non-text `primaryType` to select. `bytes`
    /// defaults to random filler (fine for a filter test); pass real PNG bytes when the test needs
    /// `thumbnail(for:)` to actually decode and cache.
    @discardableResult
    private func insertImageItem(
        into store: ClipStore,
        crypto: CryptoBox,
        bytes: Data = Data((0..<16).map { _ in UInt8.random(in: .min ... .max) })
    ) async throws -> UUID {
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.png, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .image,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    /// Real, decodable PNG bytes (a small solid swatch) so `thumbnail(for:)` produces and caches a
    /// thumbnail. Random filler can't be decoded by ImageIO, so the cache would stay empty.
    private static func realPNGBytes() -> Data {
        let image = NSImage(size: NSSize(width: 4, height: 4))
        image.lockFocus()
        NSColor.red.drawSwatch(in: NSRect(x: 0, y: 0, width: 4, height: 4))
        image.unlockFocus()
        guard let tiff = image.tiffRepresentation,
              let rep = NSBitmapImageRep(data: tiff),
              let png = rep.representation(using: .png, properties: [:]) else {
            return Data()
        }
        return png
    }

    // Regression: a single category-pill click must apply the filter on the FIRST click,
    // not lag one behind. The bug was that the CombineLatest sink re-read self.activeFilter,
    // which @Published updates in willSet AFTER the publisher fires, so refilter saw the
    // previous value. searchText escaped it only because its .debounce defers the read.
    func testCategoryFilterAppliesOnFirstChange() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        try await insertTextItem("a note", into: store, crypto: crypto)
        try await insertImageItem(into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(vm.rows.count, 2)

        // Prime the CombineLatest pipeline the way an open panel is: let the debounced
        // searchText emit its initial "" (RunLoop.main) while the filter is still .all.
        try await Task.sleep(nanoseconds: 250_000_000)
        XCTAssertEqual(vm.rows.count, 2, "priming with the .all filter keeps both rows")

        // One pill click.
        vm.activeFilter = .image

        XCTAssertEqual(vm.rows.count, 1, "filter must apply on the first change, not lag a click")
        XCTAssertEqual(vm.rows.first?.primaryType, .image)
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

    private func makeRow(
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        preview: String = "x",
        charCount: Int? = nil
    ) -> HistoryRow {
        HistoryRow(
            id: UUID(), primaryType: primaryType, sourceBundleID: nil, sourceAppName: nil,
            capturedAt: Date(), expiresAt: nil, pinned: false, redacted: redacted,
            byteSize: 0, preview: preview, labels: [], charCount: charCount
        )
    }

    /// The detail counterpart of a masked row: an `ItemDetail` whose body is `.masked` (the
    /// Core gate already fired, no content), matching `row.id` so `detailRealCount`'s
    /// `row(for:)` lookup resolves it.
    private func makeMaskedDetail(for row: HistoryRow) -> ItemDetail {
        ItemDetail(
            id: row.id, body: .masked, formats: [], sourceAppName: nil, sourceBundleID: nil,
            capturedAt: row.capturedAt, expiresAt: nil, byteSize: row.byteSize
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

    // MARK: - Arrow-key selection navigation

    func testMoveSelectionDownAdvancesAndClampsAtLast() throws {
        let vm = try makeViewModel()
        let r0 = makeRow(); let r1 = makeRow()
        vm.rows = [r0, r1]
        vm.selectedID = r0.id

        vm.moveSelection(by: 1)
        XCTAssertEqual(vm.selectedID, r1.id)

        vm.moveSelection(by: 1) // already last -> clamp, no wrap
        XCTAssertEqual(vm.selectedID, r1.id)
    }

    func testMoveSelectionUpRetreatsAndClampsAtFirst() throws {
        let vm = try makeViewModel()
        let r0 = makeRow(); let r1 = makeRow()
        vm.rows = [r0, r1]
        vm.selectedID = r1.id

        vm.moveSelection(by: -1)
        XCTAssertEqual(vm.selectedID, r0.id)

        vm.moveSelection(by: -1) // already first -> clamp, no wrap
        XCTAssertEqual(vm.selectedID, r0.id)
    }

    func testMoveSelectionWithNoSelectionLandsOnFirst() throws {
        let vm = try makeViewModel()
        let r0 = makeRow(); let r1 = makeRow()
        vm.rows = [r0, r1]
        vm.selectedID = nil

        vm.moveSelection(by: 1)
        XCTAssertEqual(vm.selectedID, r0.id)
    }

    func testMoveSelectionOnEmptyListIsNoOp() throws {
        let vm = try makeViewModel()
        vm.rows = []
        vm.selectedID = nil

        vm.moveSelection(by: 1)
        XCTAssertNil(vm.selectedID)
    }

    func testMoveSelectionInStripClampsToVisibleCells() throws {
        let vm = try makeViewModel()
        let rows = (0..<12).map { _ in makeRow() }
        vm.rows = rows
        vm.displayMode = .strip
        vm.selectedID = rows.first?.id

        // The strip shows only the first `cellCount` rows; navigation must not run past them
        // into rows the strip doesn't render.
        for _ in 0..<20 { vm.moveSelection(by: 1) }

        XCTAssertEqual(vm.selectedID, rows[QuickStripView.cellCount - 1].id)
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

    // MARK: - ui-06: quick-strip mode (display mode + transitions)

    // 1. A fresh VM (every test, and a non-quick-strip user) renders the full list.
    func testDefaultDisplayModeIsFull() throws {
        let vm = try makeViewModel()
        XCTAssertEqual(vm.displayMode, .full)
    }

    // 2. The open-mode decision reads the flag: strip iff quick-strip is on, else full.
    func testOpenModeIsStripWhenQuickStripOn() throws {
        var on = AppSettings.default
        on.quickStripMode = true
        XCTAssertEqual(try makeViewModel(settings: on).openModeForCurrentSettings(), .strip)

        var off = AppSettings.default
        off.quickStripMode = false
        XCTAssertEqual(try makeViewModel(settings: off).openModeForCurrentSettings(), .full)
    }

    // 3. requestOpen (open-from-closed) picks the mode from settings.
    func testRequestOpenSetsModeFromSettings() throws {
        var on = AppSettings.default
        on.quickStripMode = true
        let stripVM = try makeViewModel(settings: on)
        stripVM.requestOpen()
        XCTAssertEqual(stripVM.displayMode, .strip)

        var off = AppSettings.default
        off.quickStripMode = false
        let fullVM = try makeViewModel(settings: off)
        fullVM.requestOpen()
        XCTAssertEqual(fullVM.displayMode, .full)
    }

    // 4. Strip -> full expansion, and a second call stays full (idempotent, no thrash).
    func testExpandToFullSetsFull() throws {
        let vm = try makeViewModel()
        vm.displayMode = .strip

        vm.expandToFull()
        XCTAssertEqual(vm.displayMode, .full)

        vm.expandToFull()
        XCTAssertEqual(vm.displayMode, .full)
    }

    // 5. A fresh open always re-derives from settings: even after expanding to full this
    // session, requestOpen starts the next open as a strip (doesn't remember "we were full").
    func testRequestOpenReDerivesAfterExpand() throws {
        var on = AppSettings.default
        on.quickStripMode = true
        let vm = try makeViewModel(settings: on)

        vm.requestOpen()
        XCTAssertEqual(vm.displayMode, .strip)

        vm.expandToFull()
        XCTAssertEqual(vm.displayMode, .full)

        vm.requestOpen()
        XCTAssertEqual(vm.displayMode, .strip)
    }

    // Post-review fix: flipping the quick-strip toggle live-snaps the OPEN panel's mode
    // (the bug was that the toggle only took effect on the next open). Setting `settings`
    // is the path both the popover (setSettings) and the Settings window (direct push) use.
    func testQuickStripToggleSnapsDisplayModeLive() throws {
        let vm = try makeViewModel()           // default: quick-strip off, displayMode .full
        XCTAssertEqual(vm.displayMode, .full)

        var on = AppSettings.default
        on.quickStripMode = true
        vm.settings = on
        XCTAssertEqual(vm.displayMode, .strip)

        var off = on
        off.quickStripMode = false
        vm.settings = off
        XCTAssertEqual(vm.displayMode, .full)
    }

    // An unrelated settings edit (quick-strip unchanged) must NOT undo an expand-to-full
    // the user did this session, so the live-snap only fires on a real quick-strip flip.
    func testUnrelatedSettingsChangeDoesNotResetExpandedMode() throws {
        var on = AppSettings.default
        on.quickStripMode = true
        let vm = try makeViewModel(settings: on)
        vm.requestOpen()
        vm.expandToFull()
        XCTAssertEqual(vm.displayMode, .full)

        var changed = on
        changed.rowDensity = .compact          // unrelated; quick-strip still on
        vm.settings = changed
        XCTAssertEqual(vm.displayMode, .full)  // stays full, not snapped back to strip
    }

    // 6. The strip shows the first <= 9 rows, in order (one per 1-9 quick-number key).
    func testStripRowsCapsAtNine() throws {
        let vm = try makeViewModel()
        let rows = (0..<12).map { _ in makeRow() }
        vm.rows = rows

        XCTAssertEqual(vm.stripRows.count, 9)
        XCTAssertEqual(vm.stripRows.map(\.id), rows.prefix(9).map(\.id))
    }

    // 7. Fewer than nine rows -> all of them, no padding.
    func testStripRowsReturnsAllWhenFewerThanNine() throws {
        let vm = try makeViewModel()
        let rows = (0..<4).map { _ in makeRow() }
        vm.rows = rows

        XCTAssertEqual(vm.stripRows.count, 4)
        XCTAssertEqual(vm.stripRows.map(\.id), rows.map(\.id))
    }

    // 8. A strip cell's tap/quick-number reuses the same secure pasteRow(at:) -> onPaste
    // path the list uses; the strip introduces no new paste path.
    func testStripQuickNumberPasteRoutesThroughOnPaste() throws {
        var captured: (UUID, Bool)?
        let vm = try makeViewModel(onPaste: { captured = ($0, $1) })
        let rows = (0..<5).map { _ in makeRow() }
        vm.rows = rows

        vm.pasteRow(at: 2, asPlainText: false)

        XCTAssertEqual(captured?.0, rows[2].id)
        XCTAssertEqual(captured?.1, false)
    }

    // MARK: - ui-06: the shared mask gate (security-critical; the strip must mask secrets)

    // 9. A credential row masks (renders blocks), never its preview text.
    func testMaskedDisplayMasksCredential() {
        let row = makeRow(primaryType: .credential, preview: "sk-secret-token-value")
        if case .masked = maskedDisplay(for: row, isMasked: false) { return }
        XCTFail("a credential row must mask, got \(maskedDisplay(for: row, isMasked: false))")
    }

    // 10. A redacted row masks regardless of type.
    func testMaskedDisplayMasksRedacted() {
        let row = makeRow(primaryType: .text, redacted: true, preview: "was a secret")
        if case .masked = maskedDisplay(for: row, isMasked: false) { return }
        XCTFail("a redacted row must mask, got \(maskedDisplay(for: row, isMasked: false))")
    }

    // 11. Recording-mask mode masks any normal row (the on-air privacy guard).
    func testMaskedDisplayMasksWhenRecording() {
        let row = makeRow(primaryType: .text, redacted: false, preview: "ordinary text")
        if case .masked = maskedDisplay(for: row, isMasked: true) { return }
        XCTFail("recording mode must mask, got \(maskedDisplay(for: row, isMasked: true))")
    }

    // 12. A plain, non-redacted text row with isMasked off shows its preview (no over-masking).
    func testMaskedDisplayShowsPlainPreviewOtherwise() {
        let row = makeRow(primaryType: .text, redacted: false, preview: "hello world")
        XCTAssertEqual(maskedDisplay(for: row, isMasked: false), .text("hello world"))
    }

    // 13. An empty preview renders the "(empty)" marker, not blank.
    func testMaskedDisplayEmptyPreviewShowsEmptyMarker() {
        let row = makeRow(primaryType: .text, redacted: false, preview: "")
        XCTAssertEqual(maskedDisplay(for: row, isMasked: false), .text("(empty)"))
    }

    // 14. feature-17: the credential/redacted branch's default rendering (real-size off, no
    // fragments) is the FLAT default 16, regardless of the row's preview length -- the branch
    // now reads `row.charCount`, never `row.preview`, so a stray long/short preview can no
    // longer leak (even approximately) the secret's real size.
    func testMaskedDisplayDefaultIgnoresPreviewLength() {
        let long = makeRow(primaryType: .credential, preview: String(repeating: "a", count: 100))
        XCTAssertEqual(maskedDisplay(for: long, isMasked: false), .masked(count: 16))

        let short = makeRow(primaryType: .credential, preview: "ab")
        XCTAssertEqual(maskedDisplay(for: short, isMasked: false), .masked(count: 16))
    }

    // 14b. R6.6 (2026-07-05 revision): the recording branch (isMasked: true) renders the
    // CONSTANT default 16 for every row, regardless of preview length -- the old preview-derived
    // clamp (floor 16, cap 28) is gone. Zero on-air length signal, matching detailDisplay's
    // recording branch.
    func testMaskedDisplayRecordingRendersConstantSixteenRegardlessOfPreviewLength() {
        let long = makeRow(primaryType: .text, preview: String(repeating: "a", count: 100))
        XCTAssertEqual(maskedDisplay(for: long, isMasked: true), .masked(count: 16))

        let short = makeRow(primaryType: .text, preview: "ab")
        XCTAssertEqual(maskedDisplay(for: short, isMasked: true), .masked(count: 16))

        let empty = makeRow(primaryType: .text, preview: "")
        XCTAssertEqual(maskedDisplay(for: empty, isMasked: true), .masked(count: 16))
    }

    // MARK: - fix-25 (F1): detailRealCount must not leak a masked secret's length while the
    // recording mask or the panel lock is active, even though the bullet count already
    // collapses to the constant `SecretMaskDefaults.hiddenCount`. `detailRealCount` is the ONE
    // accessor both DetailPaneView call sites (pane-on and peek) read for the "N characters"
    // caption, so gating it here closes both at once. Composed with `secretCharCountLine`
    // (the exact call DetailPaneView.maskedBody makes) to pin the actually-rendered caption,
    // not just the intermediate accessor.

    func testDetailRealCountReturnsCountWhenUnlockedNotRecordingAndRealSizeOn() throws {
        var settings = AppSettings.default
        settings.showRealSecretSize = true
        let vm = try makeViewModel(settings: settings)
        let row = makeRow(primaryType: .credential, redacted: true, charCount: 43)
        vm.rows = [row]
        vm.detail = makeMaskedDetail(for: row)

        XCTAssertEqual(vm.detailRealCount, 43)
        XCTAssertEqual(secretCharCountLine(charCount: vm.detailRealCount, realSize: vm.settings.showRealSecretSize),
                       "43 characters")
    }

    func testDetailRealCountNilWhenRealSizeOff() throws {
        let vm = try makeViewModel()   // .default: showRealSecretSize is off
        let row = makeRow(primaryType: .credential, redacted: true, charCount: 43)
        vm.rows = [row]
        vm.detail = makeMaskedDetail(for: row)

        XCTAssertEqual(vm.detailRealCount, 43, "the accessor itself still returns the count; realSize gates the caption, not the accessor")
        XCTAssertNil(secretCharCountLine(charCount: vm.detailRealCount, realSize: vm.settings.showRealSecretSize),
                     "realSize off must hide the caption even though detailRealCount has a value")
    }

    // The bug scenario: maskWhileRecording + showRealSecretSize both on, a credential detail is
    // open, then a screen recording starts -- the bullets already collapse to the constant
    // mask (maskedBody -> detailDisplay's isMasked branch), but before this fix the caption
    // still read the row's real charCount, so "43 characters" sat right under 16 constant bullets.
    func testDetailRealCountNilWhileMaskedForRecording() throws {
        var settings = AppSettings.default
        settings.showRealSecretSize = true
        let vm = try makeViewModel(settings: settings)
        let row = makeRow(primaryType: .credential, redacted: true, charCount: 43)
        vm.rows = [row]
        vm.detail = makeMaskedDetail(for: row)
        XCTAssertEqual(vm.detailRealCount, 43, "precondition: unmasked, the accessor returns the row's real count")

        vm.isMaskedForRecording = true

        XCTAssertNil(vm.detailRealCount, "F1: a live recording must drop the length signal, not just the bullet count")
        XCTAssertNil(secretCharCountLine(charCount: vm.detailRealCount, realSize: vm.settings.showRealSecretSize),
                     "the rendered caption must not leak '43 characters' while the bullets show the constant mask")
    }

    // Defense in depth (mirrors rowMaskFragments' own locked/recording gate): re-populating
    // detail/rows AFTER locking proves detailRealCount itself refuses a count, not merely that
    // setLocked happens to have wiped them.
    func testDetailRealCountNilWhileLocked() throws {
        var settings = AppSettings.default
        settings.showRealSecretSize = true
        let vm = try makeViewModel(settings: settings)
        let row = makeRow(primaryType: .credential, redacted: true, charCount: 43)

        vm.setLocked(true)
        vm.rows = [row]
        vm.detail = makeMaskedDetail(for: row)

        XCTAssertNil(vm.detailRealCount, "F1: a locked panel must never surface a real count, even with stale state re-populated")
    }

    // MARK: - Auto-paste result -> Accessibility hint

    func testNotPermittedTurnsOnAccessibilityHint() throws {
        let vm = try makeViewModel()
        vm.showsAccessibilityHint = false
        vm.notePasteResult(.notPermitted)
        XCTAssertTrue(vm.showsAccessibilityHint, "a missing Accessibility grant must surface the hint")
    }

    func testPostedClearsAccessibilityHint() throws {
        let vm = try makeViewModel()
        vm.showsAccessibilityHint = true
        vm.notePasteResult(.posted)
        XCTAssertFalse(vm.showsAccessibilityHint)
    }

    func testDisabledLeavesAccessibilityHintUnchanged() throws {
        let vm = try makeViewModel()
        vm.showsAccessibilityHint = true
        vm.notePasteResult(.disabled)
        XCTAssertTrue(vm.showsAccessibilityHint, "auto-paste being off is not an Accessibility problem")
    }

    // MARK: - ui-05: Space peek + the selectedID didSet seam

    private func paneOff(_ settings: AppSettings = .default) -> AppSettings {
        var s = settings
        s.previewPaneEnabled = false
        return s
    }

    private func paneOn(_ settings: AppSettings = .default) -> AppSettings {
        var s = settings
        s.previewPaneEnabled = true
        return s
    }

    // 1. Space peeks the selected row; Space again closes it and drops the detail (no
    // plaintext lingers behind a closed peek).
    func testTogglePeekOpensThenClosesOnSelected() throws {
        let vm = try makeViewModel(settings: paneOff())
        let a = makeRow(); let b = makeRow()
        vm.rows = [a, b]
        vm.select(b.id)

        vm.togglePeek()
        XCTAssertEqual(vm.peekedID, b.id, "Space peeks the selected row")

        vm.togglePeek()
        XCTAssertNil(vm.peekedID, "Space again closes the peek")
        XCTAssertNil(vm.detail, "closing the peek drops the detail so no plaintext lingers")
    }

    // 2. Space on an empty list (no selection) does nothing.
    func testTogglePeekIsNoOpWithoutSelection() throws {
        let vm = try makeViewModel(settings: paneOff())
        vm.rows = []
        vm.selectedID = nil

        vm.togglePeek()
        XCTAssertNil(vm.peekedID, "no selection -> no peek")
    }

    // 3. Peek is the pane-OFF surface: with the pane on the detail is already visible,
    // so Space is a no-op (it must never open a second surface).
    func testTogglePeekIsNoOpWhenPaneIsOn() throws {
        let vm = try makeViewModel(settings: paneOn())
        let b = makeRow()
        vm.rows = [b]
        vm.select(b.id)

        vm.togglePeek()
        XCTAssertNil(vm.peekedID, "the pane is on; Space must not open a peek")
    }

    // 4. Arrowing away clears an open peek (the explicit-reveal UX: Space reveals each
    // time). The clear lives in the selectedID didSet, which covers the arrow writer.
    func testMoveSelectionClearsPeek() throws {
        let vm = try makeViewModel(settings: paneOff())
        let a = makeRow(); let b = makeRow()
        vm.rows = [a, b]
        vm.select(a.id)
        vm.togglePeek()
        XCTAssertEqual(vm.peekedID, a.id)

        vm.moveSelection(by: 1)
        XCTAssertNil(vm.peekedID, "arrowing to another row clears the peek")
    }

    // 5. The click path clears the peek too: the didSet seam covers EVERY selection
    // writer, not just the arrow one.
    func testSelectDifferentRowClearsPeek() throws {
        let vm = try makeViewModel(settings: paneOff())
        let b = makeRow(); let c = makeRow()
        vm.rows = [b, c]
        vm.select(b.id)
        vm.togglePeek()
        XCTAssertEqual(vm.peekedID, b.id)

        vm.select(c.id)
        XCTAssertNil(vm.peekedID, "clicking another row clears the peek")
    }

    // 6. The `oldValue != selectedID` guard: re-selecting the already-selected row is a
    // no-op that must NOT close an open peek (or restart an in-flight load).
    func testReselectingSameRowKeepsPeek() throws {
        let vm = try makeViewModel(settings: paneOff())
        let b = makeRow()
        vm.rows = [b]
        vm.select(b.id)
        vm.togglePeek()
        XCTAssertEqual(vm.peekedID, b.id)

        vm.select(b.id) // same id -> didSet early-returns
        XCTAssertEqual(vm.peekedID, b.id, "a no-op re-selection must not close the peek")
    }

    // 7. Pane on: a selection change re-targets the detail load to the new row (the
    // didSet -> refreshDetailForSelection -> loadDetail seam). Store-backed so a real
    // fullPreview runs; awaited via the internal detailTask handle (no sleeps).
    func testSelectionChangeLoadsDetailForNewSelection() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore(settings: paneOn())
        let id = try await insertTextItem("detail body", into: store, crypto: crypto)
        await vm.reload()

        vm.select(id)
        await vm.detailTask?.value

        XCTAssertEqual(vm.detail?.id, id, "the detail re-targets to the newly selected row")
        XCTAssertEqual(vm.detail?.body, .text("detail body"))
    }

    // 8. A slow load for A must never publish under B: selecting A then immediately B and
    // awaiting both leaves the detail on B (the stale-result discard via selectedID == id).
    func testStaleDetailResultIsDiscarded() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore(settings: paneOn())
        let a = try await insertTextItem("aaa", into: store, crypto: crypto)
        let b = try await insertTextItem("bbb", into: store, crypto: crypto)
        await vm.reload()

        vm.select(a)
        let firstTask = vm.detailTask
        vm.select(b)
        await firstTask?.value        // the A load (cancelled, must not publish)
        await vm.detailTask?.value    // the B load (the live one)

        XCTAssertEqual(vm.detail?.id, b, "the live selection's detail wins")
        XCTAssertNotEqual(vm.detail?.id, a, "a stale A result must never publish under B")
    }

    // 9. Settings flip: turning the pane OFF clears the detail and any peek; turning it
    // back ON reloads the detail for the current selection (the settings didSet branch).
    func testPaneFlipOffClearsDetailAndPeek() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore(settings: paneOn())
        let id = try await insertTextItem("body text", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        await vm.detailTask?.value
        XCTAssertEqual(vm.detail?.id, id, "precondition: the detail is loaded with the pane on")

        vm.settings = paneOff(vm.settings)
        XCTAssertNil(vm.detail, "flipping the pane off clears the detail")
        XCTAssertNil(vm.peekedID, "flipping the pane off clears any peek")

        vm.settings = paneOn(vm.settings)
        await vm.detailTask?.value
        XCTAssertEqual(vm.detail?.id, vm.selectedID, "flipping the pane back on reloads the detail")
    }

    // MARK: - ui-05: detailDisplay (the pane/peek mask shim, security-critical)

    private func detail(body: ItemDetail.Body) -> ItemDetail {
        ItemDetail(
            id: UUID(), body: body, formats: [], sourceAppName: nil, sourceBundleID: nil,
            capturedAt: Date(), expiresAt: nil, byteSize: 0
        )
    }

    // 10. A masked body renders blocks with the default count 16 (feature-17 raised it from 12;
    // no length signal without real-size), never text -- defense in depth on top of the Core
    // gate that already dropped content.
    func testDetailDisplayMasksCredentialDetail() {
        let d = detail(body: .masked)
        XCTAssertEqual(detailDisplay(for: d, isMasked: false), .masked(count: 16))
    }

    // 11. Recording-masked mode masks the pane body regardless of type (the on-air guard).
    func testDetailDisplayMasksWhenRecording() {
        let d = detail(body: .text("plain"))
        XCTAssertEqual(detailDisplay(for: d, isMasked: true), .masked(count: 16), "recording masks even a plain body")
    }

    // 12. No over-masking: a non-secret body shows its full text (newlines kept), and an
    // empty body renders the "(empty)" marker.
    func testDetailDisplayShowsTextOtherwise() {
        XCTAssertEqual(detailDisplay(for: detail(body: .text("a\nb")), isMasked: false), .text("a\nb"), "newlines preserved")
        XCTAssertEqual(detailDisplay(for: detail(body: .text("")), isMasked: false), .text("(empty)"), "empty body -> marker")
    }

    // ui-08: the menu-bar one-tap Paste resolves the last clip through `newestRowID`,
    // from the same snapshot `reload()` built, so a credential can't slip its paste past
    // the gate in the gap between two reads (the review's nit-1 fix).
    func testNewestRowIDIsNilBeforeReloadAndNewestAfter() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        XCTAssertNil(vm.newestRowID, "no rows loaded yet")
        _ = try await insertTextItem("older", into: store, crypto: crypto)
        let newest = try await insertTextItem("newer", into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(vm.newestRowID, newest, "resolves the newest row from the reloaded snapshot")
        XCTAssertEqual(vm.newestRowID, vm.rows.first?.id, "matches the head of the loaded rows")
    }

    // MARK: - feature-14: Move to Secure (the VM intent + the app-side composition)

    /// A passing/failing auth gate for the redacted-row reveal precondition (test 13). A local twin
    /// of HistoryPanelLockTests' FakeAuthGate (nested doubles don't cross files).
    final class FakeAuthGate: AuthGating, @unchecked Sendable {
        let result: Bool
        init(result: Bool) { self.result = result }
        func authenticate(reason: String) async -> Bool { result }
    }

    /// Thread-safe recording spy for the `AppLogging` seam, so a move-to-secure test can assert the
    /// SHAPE of the one security line and prove no clipboard content (or row id) leaked.
    final class RecordingAppLog: AppLogging, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [LogEntry] = []
        func log(_ level: LogLevel, category: String, _ message: String) {
            lock.lock(); defer { lock.unlock() }
            storage.append(LogEntry(timestamp: Date(), level: level, category: category, source: .app, message: message))
        }
        var entries: [LogEntry] {
            lock.lock(); defer { lock.unlock() }
            return storage
        }
    }

    /// Holds the move composition's in-flight Task + a weak VM back-reference so the test can await
    /// the fire-and-forget escalation deterministically (the fix-03 bar: no sleeps). `@MainActor`
    /// final class, so it is implicitly Sendable for the @Sendable Task closure.
    @MainActor
    final class MoveHarness {
        var task: Task<Void, Never>?
        weak var vm: HistoryPanelViewModel?
    }

    /// A store-backed VM whose `onMoveToSecure` mirrors `AppDelegate.moveToSecure`: store write
    /// (no TTL recompute, fix-09), search-index drop, one metadata-only `security` line, then
    /// reload -- all only on a real escalation. Returns the move closure (so a test can invoke
    /// the composition directly, bypassing the VM guard) and a `drain` that awaits the latest
    /// move Task.
    private func makeReclassifyVM(
        settings: AppSettings = .default
    ) throws -> (
        vm: HistoryPanelViewModel, store: ClipStore, query: HistoryQuery, crypto: CryptoBox,
        searchIndex: SearchIndex, appLog: RecordingAppLog, move: (UUID) -> Void, drain: () async -> Void
    ) {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let searchIndex = SearchIndex()
        let appLog = RecordingAppLog()
        let harness = MoveHarness()
        let move: (UUID) -> Void = { id in
            harness.task = Task { @MainActor in
                let changed = (try? await store.reclassifyAsCredential(id: id)) ?? false
                guard changed else { return }
                await searchIndex.remove(ids: [id])
                appLog.info("security", "Reclassified a clip to Secret")
                await harness.vm?.reload()
            }
        }
        let vm = HistoryPanelViewModel(
            query: query, settings: settings, searchIndex: searchIndex, onMoveToSecure: move, appLog: appLog
        )
        harness.vm = vm
        return (vm, store, query, crypto, searchIndex, appLog, move, { await harness.task?.value })
    }

    // 11. The intent forwards exactly the clicked row id to the app (the onPin/onDelete precedent).
    func testMoveToSecureForwardsRowID() async throws {
        var forwarded: UUID?
        let (vm, store, _, crypto) = try makeViewModelWithStore(onMoveToSecure: { forwarded = $0 })
        let id = try await insertTextItem("escalate me", into: store, crypto: crypto)
        await vm.reload()

        vm.moveToSecure(rowID: id)

        XCTAssertEqual(forwarded, id, "the intent forwards exactly the row id")
    }

    // 12. The intent is a guarded no-op when locked, when the row is already a credential, and when
    // the id is unknown -- none of these reach the app (one-way, and nothing decrypts while locked).
    func testMoveToSecureNoOpsWhenLockedOrAlreadyCredentialOrGone() async throws {
        var fired: [UUID] = []
        let (vm, store, _, crypto) = try makeViewModelWithStore(onMoveToSecure: { fired.append($0) })
        let textID = try await insertTextItem("a note", into: store, crypto: crypto)
        let credentialID = try await insertTextItem("ghp_alreadyasecret0000000000000000000000",
                                                    primaryType: .credential, into: store, crypto: crypto)
        await vm.reload()

        vm.setLocked(true)
        vm.moveToSecure(rowID: textID)
        XCTAssertTrue(fired.isEmpty, "a locked VM never forwards a move-to-secure")

        vm.setLocked(false)
        await vm.reload()
        vm.moveToSecure(rowID: credentialID)
        XCTAssertTrue(fired.isEmpty, "an already-credential row is a one-way no-op")

        vm.moveToSecure(rowID: UUID())
        XCTAssertTrue(fired.isEmpty, "an unknown id forwards nothing")
    }

    // 13. Moving a revealed (secret-shaped) row to secure re-masks it at once by clearing its
    // revealedContent, rather than waiting for the next hide/lock.
    func testMoveToSecureClearsRevealedContent() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore(authGate: FakeAuthGate(result: true))
        let id = try await insertTextItem("redacted but revealable", redacted: true, into: store, crypto: crypto)
        await vm.reload()
        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[id], "precondition: the row was revealed")

        vm.moveToSecure(rowID: id)

        XCTAssertNil(vm.revealedContent[id], "moving to secure re-masks the revealed row at once")
    }

    // 13a. SECURITY (review fix): moving an image to Secure must evict its decoded thumbnail from the
    // in-memory cache at once. The cache holds decoded plaintext keyed by row id; after the row
    // becomes a secret, `thumbnail(for:)` won't serve it (it gates on isSecretShaped), but the
    // decoded bytes would otherwise linger in the cache until lock/eviction. Drop them on the move.
    func testMoveToSecureEvictsThumbnailFromCache() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        let id = try await insertImageItem(into: store, crypto: crypto, bytes: Self.realPNGBytes())
        await vm.reload()
        let row = try XCTUnwrap(vm.rows.first(where: { $0.id == id }), "the image row is loaded")
        let thumb = await vm.thumbnail(for: row)
        XCTAssertNotNil(thumb, "precondition: the image decoded and was cached")
        XCTAssertNotNil(vm.cachedThumbnail(for: id), "precondition: the thumbnail is in the cache")

        vm.moveToSecure(rowID: id)

        XCTAssertNil(vm.cachedThumbnail(for: id),
                     "securing an image evicts its decoded thumbnail from the in-memory cache")
    }

    // 13b. SECURITY (feature-14 regression): with the preview pane on and the row's detail showing,
    // moving it to Secure drops the cached plaintext detail at ONCE. The detail follows selectedID,
    // which does not change on an in-place escalation, so without this the pane keeps rendering the
    // old decrypted body until the selection moves.
    func testMoveToSecureClearsOpenDetailImmediately() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore(settings: paneOn())
        let id = try await insertTextItem("plaintext detail body", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        await vm.detailTask?.value
        XCTAssertEqual(vm.detail?.body, .text("plaintext detail body"), "precondition: the pane shows the decrypted body")

        vm.moveToSecure(rowID: id)

        XCTAssertNil(vm.detail, "moving the shown row to Secure drops the stale plaintext detail at once")
    }

    // 13c. SECURITY (feature-14 regression, end-to-end): after the full move composition (store write
    // + reload), the pane re-derives the secured row's detail as MASKED -- never the old plaintext,
    // and not left blank.
    func testMoveToSecureReDerivesMaskedDetailAfterReload() async throws {
        let (vm, store, _, crypto, _, _, _, drain) = try makeReclassifyVM(settings: paneOn())
        let id = try await insertTextItem("body that becomes a secret", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        await vm.detailTask?.value
        XCTAssertEqual(vm.detail?.body, .text("body that becomes a secret"), "precondition: plaintext detail shown")

        vm.moveToSecure(rowID: id)
        await drain()                 // store write + index drop + reload
        await vm.detailTask?.value    // the reload's masked re-derive

        XCTAssertEqual(vm.detail?.body, .masked, "the pane re-derives the secured row's detail as masked")
    }

    // 13d. SECURITY (feature-14 regression): the same immediate drop holds for an OPEN PEEK (pane
    // off): securing the peeked row clears its detail at once rather than keeping plaintext behind
    // the peek.
    func testMoveToSecureClearsOpenPeekDetailImmediately() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore(settings: paneOff())
        let id = try await insertTextItem("peeked plaintext body", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        vm.togglePeek()
        await vm.detailTask?.value
        XCTAssertEqual(vm.peekedID, id, "precondition: the row is peeked")
        XCTAssertEqual(vm.detail?.body, .text("peeked plaintext body"), "precondition: the peek shows the decrypted body")

        vm.moveToSecure(rowID: id)

        XCTAssertNil(vm.detail, "securing the peeked row drops its plaintext detail at once")
    }

    // 7. SECURITY: the now-secret row is dropped from the in-memory search index, so its plaintext
    // can neither be matched nor confirmed this session (the confirmation-oracle leak the light
    // plan missed).
    func testReclassifiedContentIsNoLongerSearchable() async throws {
        let (vm, store, query, crypto, searchIndex, _, _, drain) = try makeReclassifyVM()
        let id = try await insertTextItem("uniquesearchtoken", into: store, crypto: crypto)
        await searchIndex.rebuildIfNeeded { try await query.indexableEntries(now: Date()) }
        await vm.reload()

        let beforeHits = await searchIndex.matchingIDs(for: "uniquesearchtoken")
        XCTAssertEqual(beforeHits, Set([id]), "precondition: the row is searchable by its plaintext")
        vm.refilter(searchText: "uniquesearchtoken", filter: .all)
        await vm.searchTask?.value
        XCTAssertEqual(vm.rows.map(\.id), [id], "precondition: search surfaces the row")

        vm.moveToSecure(rowID: id)
        await drain()

        let afterHits = await searchIndex.matchingIDs(for: "uniquesearchtoken")
        XCTAssertEqual(afterHits, Set<UUID>(), "the now-secret row is gone from the in-memory search index")
        vm.refilter(searchText: "uniquesearchtoken", filter: .all)
        await vm.searchTask?.value
        XCTAssertFalse(vm.rows.contains(where: { $0.id == id }), "and the panel no longer surfaces it by content")
    }

    // 14. SECURITY: a real escalation emits exactly one metadata-only `security` line (no content,
    // no row id); a no-op (the store reports the row is already a secret) emits none.
    func testReclassifyLogsMetadataOnlySecurityLine() async throws {
        let (vm, store, _, crypto, _, appLog, move, drain) = try makeReclassifyVM()
        let plaintext = "ghp_supersecrettokenvalue00000000000000"
        let id = try await insertTextItem(plaintext, into: store, crypto: crypto)
        await vm.reload()

        vm.moveToSecure(rowID: id)
        await drain()

        let securityLines = appLog.entries.filter { $0.category == "security" }
        XCTAssertEqual(securityLines.count, 1, "exactly one security line per real escalation")
        XCTAssertEqual(securityLines.first?.level, .info)
        XCTAssertEqual(securityLines.first?.message, "Reclassified a clip to Secret")
        XCTAssertFalse(securityLines.first?.message.contains(plaintext) ?? true, "no clipboard content in the log")
        XCTAssertFalse(securityLines.first?.message.contains(id.uuidString) ?? true, "not even the row id")

        // Invoke the composition directly on the now-credential row: the store returns false, so the
        // app logs nothing further (the no-op path).
        move(id)
        await drain()
        XCTAssertEqual(appLog.entries.filter { $0.category == "security" }.count, 1,
                       "a no-op reclassify (already a secret) emits no second line")
    }

    // MARK: - ui-17: the Move to Secure menu route + the Secrets-filter-follow

    // ui-17.5. The menu route reaches the ONE intent: performMenuAction(.moveToSecure, rowID:) on a
    // non-secret row forwards exactly that id, so the menu and the inline shield converge on
    // moveToSecure (no second reclassify path).
    func testPerformMenuActionMoveToSecureRoutesToIntent() async throws {
        var forwarded: UUID?
        let (vm, store, _, crypto) = try makeViewModelWithStore(onMoveToSecure: { forwarded = $0 })
        let id = try await insertTextItem("escalate via menu", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.moveToSecure, rowID: id)

        XCTAssertEqual(forwarded, id, "the menu route reaches the one moveToSecure intent with the row id")
    }

    // ui-17.6. The distinctive UX: securing a row while a specific (non-Secrets) category filter is
    // active follows the row to the Secrets pill, so it stays on screen rather than silently
    // vanishing when the reload re-files it as a credential the current filter excludes.
    func testMoveToSecureFollowsFilterToSecretsFromCategory() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        let id = try await insertTextItem("a note filed under Text", into: store, crypto: crypto)
        await vm.reload()
        vm.activeFilter = .text

        vm.moveToSecure(rowID: id)

        XCTAssertEqual(vm.activeFilter, .credential,
                       "securing a row from a category filter follows it to Secrets")
    }

    // ui-17.7. From the All filter the secured row stays visible regardless, so the filter is left
    // untouched.
    func testMoveToSecureLeavesAllFilterUnchanged() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        let id = try await insertTextItem("a note", into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(vm.activeFilter, .all, "precondition: All is the default filter")

        vm.moveToSecure(rowID: id)

        XCTAssertEqual(vm.activeFilter, .all, "All stays put: the secured row is still visible under it")
    }

    // ui-17.8. From the Secrets filter the secured row lands there on reload, so the filter is left
    // untouched.
    func testMoveToSecureLeavesSecretsFilterUnchanged() async throws {
        let (vm, store, _, crypto) = try makeViewModelWithStore()
        let id = try await insertTextItem("a note", into: store, crypto: crypto)
        await vm.reload()
        vm.activeFilter = .credential

        vm.moveToSecure(rowID: id)

        XCTAssertEqual(vm.activeFilter, .credential, "Secrets stays put: the secured row lands here on reload")
    }

    // ui-17.9. SECURITY: the filter-follow runs ONLY on a real escalation, because it sits after the
    // guard. With a category filter active, a locked VM, an already-credential row, and an unknown id
    // each leave the filter untouched AND forward nothing -- a no-op never moves the user's filter.
    func testMoveToSecureDoesNotFollowFilterOnNoOp() async throws {
        var fired: [UUID] = []
        let (vm, store, _, crypto) = try makeViewModelWithStore(onMoveToSecure: { fired.append($0) })
        let textID = try await insertTextItem("a note", into: store, crypto: crypto)
        let credentialID = try await insertTextItem("ghp_alreadyasecret0000000000000000000000",
                                                    primaryType: .credential, into: store, crypto: crypto)
        await vm.reload()

        // Locked: the guard returns before both the forward and the follow.
        vm.activeFilter = .text
        vm.setLocked(true)
        vm.moveToSecure(rowID: textID)
        XCTAssertEqual(vm.activeFilter, .text, "a locked VM never moves the filter")
        XCTAssertTrue(fired.isEmpty, "and forwards nothing")

        // Already a credential: the one-way guard returns, leaving the filter alone.
        vm.setLocked(false)
        await vm.reload()
        vm.activeFilter = .text
        vm.moveToSecure(rowID: credentialID)
        XCTAssertEqual(vm.activeFilter, .text, "an already-credential row never moves the filter")
        XCTAssertTrue(fired.isEmpty, "and forwards nothing")

        // Unknown id: nothing to escalate, so the filter stays.
        vm.moveToSecure(rowID: UUID())
        XCTAssertEqual(vm.activeFilter, .text, "an unknown id never moves the filter")
        XCTAssertTrue(fired.isEmpty, "and forwards nothing")
    }

    // MARK: - ui-17: the inline-shield visibility predicate (pure, shared with the menu)

    // ui-17.10. The shield is OFFERED for non-secret rows: isSecretShaped is false for text, link,
    // image, and code rows (the one predicate the shield and the menu entry both gate on).
    func testShieldPredicateShownForNonSecretRows() {
        for type in [PrimaryType.text, .link, .image, .code] {
            XCTAssertFalse(isSecretShaped(makeRow(primaryType: type)),
                           "\(type) is not secret-shaped, so the shield is offered")
        }
    }

    // ui-17.11. SECURITY: the shield is HIDDEN for secret rows: isSecretShaped is true for a
    // credential row and for a redacted row, so the escalate is never offered on something already
    // secret (the same gate behind the menu entry; visibility can't drift between the two surfaces).
    func testShieldPredicateHiddenForSecretRows() {
        XCTAssertTrue(isSecretShaped(makeRow(primaryType: .credential)),
                      "a credential row is secret-shaped, so the shield is hidden")
        XCTAssertTrue(isSecretShaped(makeRow(redacted: true)),
                      "a redacted row is secret-shaped, so the shield is hidden")
    }
}
#endif
