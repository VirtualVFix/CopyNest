// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
import SwiftUI
import Combine
import GRDB
import CryptoKit
@testable import CopyNestCore
@testable import CopyNestUI

/// ui-08: the rich popover's content model and its one-tap Paste routing. Two security
/// arguments these cases lock in:
///   - the last clip renders through the EXISTING `maskedDisplay` gate (never a local
///     `if`), so a credential or a live recording masks on this new surface exactly as it
///     does in a panel row -- no plaintext leak. The empty-history case hides the block.
///   - one-tap Paste reuses the SHIPPED gated funnel: a credential last clip routes
///     through the same `pasteRow(id:)` -> `requestPaste` -> `deliverGated` the panel
///     uses, so it demands Touch ID and cannot leak without a passing gate. The app's
///     `pasteLastClip()` resolves the newest visible row and calls exactly this path, so
///     the VM-level proof is the popover's paste guarantee.
///
/// The popover renders `maskedDisplay(for:isMasked: model.isMaskedForRecording)` per recent
/// clip in `clipPreview`, so these assert that same call -- the model + the shared shim ARE
/// the masking decision; the SwiftUI body is a thin consumer (review/live-verified). NOT
/// unit-reachable here, so review/live-verified:
///   - the paste-target remember at popover-open (AppDelegate wires
///     `MenuBarController.onPopoverWillShow` to `refreshMenuBarCount` + `rememberActiveApp`,
///     which fires before the popover's Paste). AppDelegate is an NSApplicationDelegate
///     that owns a real NSStatusItem/NSPopover and is not constructible under `swift test`
///     (the window server abort), so the remember-before-paste ordering is review-verified;
///     the credential-gates guarantee below is the popover's substantive paste contract.
///   - the NSPopover show + the `popoverDidShow` sharingType set from `ScreenCapturePolicy`.
@MainActor
final class MenuBarPopoverModelTests: XCTestCase {
    private let base = Date(timeIntervalSince1970: 1_750_000_000)

    // MARK: - Row factory (mirrors HistoryPanelLockTests.makeRow)

    private func makeRow(
        id: UUID = UUID(),
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        preview: String = "hello world",
        charCount: Int? = nil,
        maskHead: String? = nil,
        maskTail: String? = nil
    ) -> HistoryRow {
        HistoryRow(
            id: id, primaryType: primaryType, sourceBundleID: nil, sourceAppName: nil,
            capturedAt: base, expiresAt: nil, pinned: false, redacted: redacted,
            byteSize: 0, preview: preview, labels: [], charCount: charCount,
            maskHead: maskHead, maskTail: maskTail
        )
    }

    /// The masking decision the popover makes for its current model, byte-identical to
    /// `MenuBarPopoverContent.clipPreview` (feature-17 R7: the popover now follows the panel's
    /// mask rules, fragments included -- fed from the model's own `secretMaskStyle`/
    /// `showRealSecretSize`, not a hard-coded false/nil).
    private func display(for model: MenuBarPopoverModel) -> RowDisplayText? {
        guard let row = model.recentClips.first else { return nil }
        return maskedDisplay(
            for: row, isMasked: model.isMaskedForRecording, realSize: model.showRealSecretSize,
            fragments: SecretMaskPolicy.renderFragments(
                style: model.secretMaskStyle, head: row.maskHead, tail: row.maskTail, charCount: row.charCount
            )
        )
    }

    /// The masking decision the popover makes for EVERY recent row, in order. The `ForEach`
    /// in `clipPreview` runs `maskedDisplay` per row, so this mirrors the whole list, not just
    /// the head row -- a secret at any position must mask.
    private func displays(for model: MenuBarPopoverModel) -> [RowDisplayText] {
        model.recentClips.map { row in
            maskedDisplay(
                for: row, isMasked: model.isMaskedForRecording, realSize: model.showRealSecretSize,
                fragments: SecretMaskPolicy.renderFragments(
                    style: model.secretMaskStyle, head: row.maskHead, tail: row.maskTail, charCount: row.charCount
                )
            )
        }
    }

    // MARK: - Last-clip masking (the shared gate, no fork)

    // 1. A plain text last clip shows its preview (the popover renders content for a
    // non-secret, exactly like a row).
    func testTextLastClipShowsPreview() {
        let model = MenuBarPopoverModel(recentClips: [makeRow(preview: "a copied note")])
        XCTAssertEqual(display(for: model), .text("a copied note"),
                       "a plain last clip renders its preview text")
    }

    // 2. A credential last clip is masked: the popover never shows a secret's plaintext,
    // the same gate as a panel row (a credential's preview is already empty, so the gate
    // masks it regardless).
    func testCredentialLastClipIsMasked() {
        let model = MenuBarPopoverModel(recentClips: [makeRow(primaryType: .credential, preview: "")])
        guard case .masked = display(for: model) else {
            return XCTFail("a credential last clip must mask, never show plaintext")
        }
    }

    // 2b. A redacted last clip masks too (the storeMasked / synced-row shape), through the
    // same gate.
    func testRedactedLastClipIsMasked() {
        let model = MenuBarPopoverModel(recentClips: [makeRow(redacted: true, preview: "")])
        guard case .masked = display(for: model) else {
            return XCTFail("a redacted last clip must mask")
        }
    }

    // 2d. feature-17 R7 (2026-07-05 revision supersedes the earlier fragment-free posture): the
    // popover follows the SAME mask rules as the panel now -- real-size ON renders the row's real
    // charCount, exactly like `HistoryRowView`/`DetailPaneView` would for the identical row.
    // Compatible with the popover's zero-decrypt posture because fragments are row metadata.
    func testCredentialLastClipRealSizeMatchesThePanelShimForTheSameRow() {
        let row = makeRow(primaryType: .credential, preview: "", charCount: 6)
        let model = MenuBarPopoverModel(recentClips: [row], showRealSecretSize: true)
        guard case .masked(let spec) = display(for: model) else {
            return XCTFail("a credential last clip must mask")
        }
        let panelSpec = secretMaskSpec(realSize: true, charCount: row.charCount, fragments: nil)
        XCTAssertEqual(spec, panelSpec, "the popover's real-size MaskSpec must match the panel shim's, byte-identical")
        XCTAssertEqual(spec, MaskSpec(bulletCount: 6, head: nil, tail: nil))
    }

    // 2e. Popover parity, partial style + real size: a row carrying stored fragments renders the
    // SAME MaskSpec through the popover as it would through the panel's `rowMaskFragments` ->
    // `maskedDisplay` path for the identical row.
    func testCredentialLastClipPartialStylePlusRealSizeMatchesThePanelShim() {
        let row = makeRow(primaryType: .credential, preview: "", charCount: 16, maskHead: "1234", maskTail: "3456")
        let model = MenuBarPopoverModel(recentClips: [row], secretMaskStyle: .showEnds, showRealSecretSize: true)
        guard case .masked(let spec) = display(for: model) else {
            return XCTFail("a credential last clip must mask")
        }
        let panelFragments = SecretMaskPolicy.renderFragments(style: .showEnds, head: row.maskHead, tail: row.maskTail, charCount: row.charCount)
        let panelSpec = secretMaskSpec(realSize: true, charCount: row.charCount, fragments: panelFragments)
        XCTAssertEqual(spec, panelSpec)
        XCTAssertEqual(spec, MaskSpec(bulletCount: 8, head: "1234", tail: "3456"))
    }

    // 2f. Default settings (hideAll, real-size off) still render the flat default-16, matching
    // the pre-revision behavior for a user who never opts in.
    func testCredentialLastClipDefaultSettingsStillRendersFlatSixteen() {
        let model = MenuBarPopoverModel(recentClips: [
            makeRow(primaryType: .credential, preview: "", charCount: 6, maskHead: nil, maskTail: "abc")
        ])
        guard case .masked(let spec) = display(for: model) else {
            return XCTFail("a credential last clip must mask")
        }
        XCTAssertEqual(spec, MaskSpec(bulletCount: 16, head: nil, tail: nil),
                       "hideAll (the default) ignores stored fragments/charCount entirely")
    }

    // 2g. Recording beats fragments/real-size: the constant 16, no fragments, matching the panel.
    func testRecordingRendersConstantSixteenIgnoringFragmentsAndRealSize() {
        let row = makeRow(primaryType: .credential, preview: "", charCount: 16, maskHead: "1234", maskTail: "3456")
        let model = MenuBarPopoverModel(
            recentClips: [row], isMaskedForRecording: true, secretMaskStyle: .showEnds, showRealSecretSize: true
        )
        guard case .masked(let spec) = display(for: model) else {
            return XCTFail("a credential last clip must mask")
        }
        XCTAssertEqual(spec, MaskSpec(bulletCount: 16, head: nil, tail: nil),
                       "recording ignores fragments/realSize entirely, same as the panel")
    }

    // 2c. A credential anywhere in the list masks, not just the head row: the popover renders
    // each recent clip through the same per-row gate, so a secret at position 2 is masked while
    // the plain rows around it still show their preview.
    func testCredentialMasksAtAnyPositionInList() {
        let model = MenuBarPopoverModel(recentClips: [
            makeRow(preview: "first note"),
            makeRow(primaryType: .credential, preview: ""),
            makeRow(preview: "third note")
        ])
        let shown = displays(for: model)
        XCTAssertEqual(shown.count, 3)
        XCTAssertEqual(shown[0], .text("first note"), "a plain row before the secret still shows its preview")
        guard case .masked = shown[1] else {
            return XCTFail("a credential at position 2 must mask, never show plaintext")
        }
        XCTAssertEqual(shown[2], .text("third note"), "a plain row after the secret still shows its preview")
    }

    // 3. A live recording masks EVERY last clip, even a plain one: the menu-bar surface
    // hides on-air exactly like the panel (`isMaskedForRecording` flows into the gate).
    func testRecordingMasksEveryLastClip() {
        let model = MenuBarPopoverModel(
            recentClips: [makeRow(preview: "ordinary text")],
            isMaskedForRecording: true
        )
        guard case .masked = display(for: model) else {
            return XCTFail("a live recording must mask the menu-bar last clip too")
        }
    }

    // 4. Empty history / fresh launch: lastClip == nil hides the last-clip block (the
    // popover shows only the quick row + commands; `if let row = model.lastClip` gates it).
    func testEmptyHistoryHidesLastClipBlock() {
        let model = MenuBarPopoverModel(recentClips: [])
        XCTAssertTrue(model.recentClips.isEmpty, "no recent clips -> the model carries none to render")
        XCTAssertNil(display(for: model), "the recent-clips block is absent when there is no clip")
    }

    // MARK: - Quick-row + header state reflection (live, not stale)

    // 5. The quick row reflects the live paused label: paused -> the Pause control reads
    // "Resume" (the popover is rebuilt from the current `paused` on every open).
    func testQuickRowReflectsPausedLabel() {
        let paused = MenuBarPopoverModel(recentClips: [], paused: true)
        let running = MenuBarPopoverModel(recentClips: [], paused: false)
        XCTAssertTrue(paused.paused, "paused state flows into the model that titles the quick-row button")
        XCTAssertFalse(running.paused)
    }

    // 6. The locked state flows into the model (it drives the icon's lock badge via
    // updateState and any lock affordance in the popover).
    func testLockedStateInModel() {
        let locked = MenuBarPopoverModel(recentClips: [], isLocked: true)
        XCTAssertTrue(locked.isLocked, "isLocked flows into the model the icon reads for its lock badge")
    }

    // 7. The header count and the iCloud line render from the model: itemCount is carried
    // verbatim; cloudStatusText is the "Synced" stub (feature-12 not built).
    func testCountAndCloudStatusRender() {
        let model = MenuBarPopoverModel(recentClips: [], itemCount: 42, cloudStatusText: "Synced")
        XCTAssertEqual(model.itemCount, 42, "the header shows the fed count")
        XCTAssertEqual(model.cloudStatusText, "Synced", "the iCloud line renders the stub status")
    }

    // MARK: - ui-18: the popover Inbox slice

    // 13. The popover renders the Inbox slice (Active ∪ Snoozed ∪ Closed-this-session), so the model
    // carries every entry WITH its state: UserNoticeView styles active/snoozed/closed distinctly
    // (full vs dimmed + pill). This replaces ui-12's single `notice` card.
    func testPopoverModelCarriesInboxSlice() {
        let active = NoticeEntry(notice: .oversizedImage(limitBytes: 10 * 1024 * 1024), state: .active)
        let snoozed = NoticeEntry(notice: .captureFailed(reason: .unreadable), state: .snoozed)
        let closed = NoticeEntry(
            notice: .watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A"), state: .closed)
        let model = MenuBarPopoverModel(recentClips: [], inbox: [active, snoozed, closed])

        XCTAssertEqual(model.inbox.map(\.state), [.active, .snoozed, .closed],
                       "the popover carries each inbox entry's state so snoozed/closed render distinctly")
        XCTAssertEqual(model.inbox.map(\.id), [active.id, snoozed.id, closed.id])
    }

    // 14. A click->popover sets the focused id, carried into the model so the inbox can scroll to and
    // highlight that entry on appear (opening changes no lifecycle state, which is Core-tested).
    func testPopoverModelCarriesFocusedID() {
        let entry = NoticeEntry(notice: .oversizedImage(limitBytes: 10 * 1024 * 1024), state: .active)
        let model = MenuBarPopoverModel(recentClips: [], inbox: [entry], focusedNoticeID: entry.id)
        XCTAssertEqual(model.focusedNoticeID, entry.id,
                       "the focus id is carried so the inbox scrolls/highlights the clicked notice")
    }

    // The empty Inbox carries no entries, so the popover hides the notice block entirely.
    func testEmptyInboxHidesNoticeBlock() {
        let model = MenuBarPopoverModel(recentClips: [])
        XCTAssertTrue(model.inbox.isEmpty, "no notices -> the popover renders no inbox block")
        XCTAssertNil(model.focusedNoticeID)
    }

    // MARK: - One-tap Paste routing (the shipped gated funnel)

    /// The gate spy from HistoryPanelLockTests: a scripted result + the recorded reasons,
    /// so a test asserts both the count and that the credential reason fired.
    final class FakeAuthGate: AuthGating, @unchecked Sendable {
        var result: Bool
        private(set) var reasons: [String] = []
        init(result: Bool) { self.result = result }
        func authenticate(reason: String) async -> Bool {
            reasons.append(reason)
            return result
        }
    }

    /// A store-backed VM wired to the given gate, the panel's paste funnel. `pasteLastClip`
    /// in the app resolves the newest visible row and calls `paste(rowID:)`, which is this
    /// VM's `pasteRow(id:)` -> `requestPaste` -> `deliverGated`; driving that here proves
    /// the popover's one-tap Paste gates a credential.
    private func makeVM(
        gate: AuthGating?,
        requireForCredentials: Bool = true,
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in }
    ) throws -> (vm: HistoryPanelViewModel, store: ClipStore, crypto: CryptoBox) {
        var settings = AppSettings.default
        settings.requireTouchIDForCredentials = requireForCredentials
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(
            query: query,
            settings: settings,
            now: { self.base },
            authGate: gate,
            onPaste: { id, asPlain, _ in onPaste(id, asPlain) }
        )
        return (vm, store, crypto)
    }

    @discardableResult
    private func insertCredential(_ text: String, into store: ClipStore, crypto: CryptoBox) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .credential,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    // 8. A credential last clip's one-tap Paste consults the gate and fires onPaste only
    // after a PASSING auth (the popover cannot leak a credential without Touch ID). This is
    // the same funnel `pasteLastClip()` drives.
    func testOneTapPasteCredentialGatePassFires() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted: [(UUID, Bool)] = []
        let (vm, store, crypto) = try makeVM(gate: gate, onPaste: { pasted.append(($0, $1)) })
        let id = try await insertCredential("ghp_pastelastclip00000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)   // the path pasteLastClip routes through
        await vm.pasteGateTask?.value

        XCTAssertEqual(pasted.map(\.0), [id], "the last clip pastes once, only after the gate passes")
        XCTAssertEqual(gate.reasons, ["paste a stored credential"], "the credential paste consulted the gate")
    }

    // 9. A credential last clip's one-tap Paste with a FAILING gate never reaches onPaste:
    // a denied Touch ID means the popover delivers nothing.
    func testOneTapPasteCredentialGateFailDoesNotFire() async throws {
        let gate = FakeAuthGate(result: false)
        var pasted = false
        let (vm, store, crypto) = try makeVM(gate: gate, onPaste: { _, _ in pasted = true })
        let id = try await insertCredential("ghp_neverpastes000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)
        await vm.pasteGateTask?.value

        XCTAssertFalse(pasted, "a failed gate blocks the one-tap Paste: no leak")
        XCTAssertEqual(gate.reasons.count, 1, "the gate was consulted once before any paste")
    }

    // 10. A credential last clip's one-tap Paste with a NIL gate fails closed: nothing
    // pastes (the popover can never deliver a secret without a working gate).
    func testOneTapPasteCredentialNilGateFailsClosed() async throws {
        var pasted = false
        let (vm, store, crypto) = try makeVM(gate: nil, onPaste: { _, _ in pasted = true })
        let id = try await insertCredential("ghp_nilgatefailsclosed00000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)
        await vm.pasteGateTask?.value

        XCTAssertFalse(pasted, "a nil gate fails closed for a credential one-tap Paste")
    }

    // 11. A plain (non-secret) last clip pastes unprompted: the gate is only for secrets,
    // so the common case keeps today's instant behavior.
    func testOneTapPastePlainClipUnprompted() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted: [(UUID, Bool)] = []
        let (vm, store, crypto) = try makeVM(gate: gate, onPaste: { pasted.append(($0, $1)) })
        let bytes = Data("ordinary".utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .text,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        await vm.reload()

        vm.pasteRow(id: item.id, asPlainText: false)

        XCTAssertNil(vm.pasteGateTask, "a non-secret last clip spawns no gate task")
        XCTAssertEqual(pasted.map(\.0), [item.id], "a plain last clip pastes synchronously, no prompt")
        XCTAssertTrue(gate.reasons.isEmpty, "no prompt for a non-secret last clip")
    }

    // 12. A row revealed this session pastes without a second prompt: the seconds-old grant
    // covers the one-tap Paste, so a credential the user already unlocked in the panel pastes
    // from the popover without re-prompting (the panel VM is the single source of truth the
    // popover's paste drives through the app).
    func testOneTapPasteRevealedCredentialNoSecondPrompt() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted = false
        let (vm, store, crypto) = try makeVM(gate: gate, onPaste: { _, _ in pasted = true })
        let id = try await insertCredential("ghp_revealthenpastelastclip0000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertEqual(gate.reasons.count, 1, "precondition: revealing prompted once")

        vm.pasteRow(id: id, asPlainText: false)

        XCTAssertNil(vm.pasteGateTask, "a revealed row needs no second gate for the one-tap Paste")
        XCTAssertTrue(pasted, "the revealed grant lets the one-tap Paste fire")
        XCTAssertEqual(gate.reasons.count, 1, "still one prompt total: the reveal covered the paste")
    }

    // MARK: - ui-16: the screenshot folder-watch switch

    // The switch is a thin SwiftUI Toggle over `MenuBarPopoverContent.screenshotCaptureBinding`;
    // the body is review/live-verified, so the binding IS the on/off + action decision and is the
    // unit seam (the same role `maskedDisplay` plays for the last clip). This toggle only flips the
    // already-shipped `screenshotAutoCaptureEnabled` folder-watch gate, never any new capture path.

    // 15. The switch reflects the live setting: an on model reads on, an off model reads off. The
    // model is rebuilt from settings on every popover open (refreshMenuBarCount -> updateState), so
    // this is the per-open reflection the quick-row Pause/Resume label also gets.
    func testScreenshotSwitchReflectsSetting() {
        let on = MenuBarPopoverModel(recentClips: [], screenshotCaptureEnabled: true)
        let off = MenuBarPopoverModel(recentClips: [], screenshotCaptureEnabled: false)
        XCTAssertTrue(on.screenshotCaptureEnabled, "screenshotAutoCaptureEnabled flows into the model the switch reads")
        XCTAssertFalse(off.screenshotCaptureEnabled)
    }

    // 16. The switch's binding reads the current model, so a popover open after the setting changed
    // shows the fresh position (the content is rebuilt per open, exactly like the Pause label).
    func testScreenshotSwitchBindingReadsModel() {
        let enabled = MenuBarPopoverContent(
            model: MenuBarPopoverModel(recentClips: [], screenshotCaptureEnabled: true), onAction: { _ in })
        let disabled = MenuBarPopoverContent(
            model: MenuBarPopoverModel(recentClips: [], screenshotCaptureEnabled: false), onAction: { _ in })
        XCTAssertTrue(enabled.screenshotCaptureBinding.wrappedValue, "an on setting shows the switch on")
        XCTAssertFalse(disabled.screenshotCaptureBinding.wrappedValue, "an off setting shows the switch off")
    }

    // 17. Flipping the switch emits exactly one .toggleScreenshotCapture and nothing else: the
    // popover never writes the setting itself, it routes through AppDelegate's update(settings:) like
    // the quick row, so the watcher reacts live and the change is logged once by the settings observer.
    func testScreenshotSwitchFlipEmitsToggleAction() {
        var actions: [MenuBarController.Action] = []
        let content = MenuBarPopoverContent(
            model: MenuBarPopoverModel(recentClips: [], screenshotCaptureEnabled: true),
            onAction: { actions.append($0) })

        content.screenshotCaptureBinding.wrappedValue = false   // the user flips the switch off

        guard actions.count == 1, case .toggleScreenshotCapture = actions[0] else {
            return XCTFail("flipping the switch emits exactly one .toggleScreenshotCapture action")
        }
    }

    // MARK: - fix-10: the locked recent-clips block (Decision 4)

    // The pure decision `clipPreview` makes for the recent-clips block, mirroring how `display`
    // above mirrors `clipPreview`'s per-row masking. Locked wins over "has clips" -- a locked
    // popover renders ONE placeholder row, never N (masked or not); this is the seam that proves
    // the view's branch ORDER, not just the model's fields.
    private func recentBlockState(for model: MenuBarPopoverModel) -> MenuBarPopoverContent.RecentBlockState {
        MenuBarPopoverContent.recentBlockState(for: model)
    }

    // 18. Locked + empty renders the locked placeholder, not the "no clips yet" hidden state:
    // the two must stay distinguishable (the plan's F1 fix -- a locked popover must say so, not
    // silently look like a fresh, empty history).
    func testLockedEmptyShowsLockedPlaceholderNotHidden() {
        let model = MenuBarPopoverModel(recentClips: [], isLocked: true)
        XCTAssertEqual(recentBlockState(for: model), .locked,
                       "locked + no clips must render the locked placeholder, distinct from hidden")
    }

    // 19. Unlocked + empty stays hidden (today's "no clips yet" behavior, case 4, unchanged).
    func testUnlockedEmptyStaysHidden() {
        let model = MenuBarPopoverModel(recentClips: [], isLocked: false)
        XCTAssertEqual(recentBlockState(for: model), .hidden)
    }

    // 20. Locked wins over "has clips": even if a caller somehow fed non-empty recentClips
    // alongside isLocked (AppDelegate never does -- PopoverLockPolicy zeroes the fetch -- but the
    // VIEW must not trust that), the view must still show the ONE locked placeholder, never the
    // clip list. This is the defense-in-depth precedence the plan calls for.
    func testLockedWithClipsStillShowsLockedPlaceholder() {
        let model = MenuBarPopoverModel(recentClips: [makeRow(preview: "should never render")], isLocked: true)
        XCTAssertEqual(recentBlockState(for: model), .locked,
                       "locked must win over a non-empty recentClips: never N rows while locked")
    }

    // 21. Unlocked + clips renders the clip list (today's normal behavior, unchanged).
    func testUnlockedWithClipsShowsClips() {
        let rows = [makeRow(preview: "a note")]
        let model = MenuBarPopoverModel(recentClips: rows, isLocked: false)
        XCTAssertEqual(recentBlockState(for: model), .clips(rows))
    }

    // 22. The locked placeholder routes to the SAME gate `.openHistory` uses: the popover cannot
    // paste from a locked state, so the only affordance is "go authenticate in the real panel."
    func testLockedPlaceholderActionRoutesToOpenHistory() {
        guard case .openHistory = MenuBarPopoverContent.lockedPlaceholderAction else {
            return XCTFail("the locked placeholder row must route to .openHistory, the real auth gate")
        }
    }

    // MARK: - fix-24: the quick-row Lock/Unlock control

    // 23. Unlocked: the quick-row control reads Lock and dispatches .lockNow -- today's
    // immediate-lock behavior, pinned so it can't regress while fixing the locked side.
    func testLockControlUnlockedReadsLockAndLocksImmediately() {
        let spec = MenuBarPopoverContent.lockControlSpec(
            for: MenuBarPopoverModel(recentClips: [], isLocked: false))
        XCTAssertEqual(spec.title, "Lock")
        XCTAssertEqual(spec.systemImage, "lock.fill")
        guard case .lockNow = spec.action else {
            return XCTFail("unlocked control must dispatch .lockNow")
        }
    }

    // 24. Locked: the quick-row control reads Unlock and routes to the SAME .openHistory gate
    // the locked placeholder row uses (fix-10) -- no new popover-local auth path. Opening the
    // panel while locked auto-fires requestUnlock, so this IS the unlock affordance.
    func testLockControlLockedReadsUnlockAndRoutesToOpenHistory() {
        let spec = MenuBarPopoverContent.lockControlSpec(
            for: MenuBarPopoverModel(recentClips: [], isLocked: true))
        XCTAssertEqual(spec.title, "Unlock")
        XCTAssertEqual(spec.systemImage, "lock.open.fill")
        guard case .openHistory = spec.action else {
            return XCTFail("locked control must dispatch .openHistory, the real auth gate")
        }
    }
}
#endif
