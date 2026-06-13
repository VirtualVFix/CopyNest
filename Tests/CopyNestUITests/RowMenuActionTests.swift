// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
import Combine
import GRDB
import CryptoKit
@testable import CopyNestCore
@testable import CopyNestUI

/// ui-07: `performMenuAction` dispatch plus the new VM actions, on a store-backed
/// `HistoryPanelViewModel` with the feature-05 `FakeAuthGate`. The security arguments
/// these cases lock in:
///   - copy of a secret == paste of a secret: `copyRow` shares `deliverGated` with
///     `requestPaste`, so the gate is consulted for a secret-shaped row when
///     `requireTouchIDForCredentials` is on; a failed/nil gate never fires `onCopy`
///     (fail closed); a revealed row skips the second prompt; a non-secret never prompts,
///   - Open URL can touch neither a secret nor an arbitrary scheme: it is visible only on
///     non-secret link rows, the read fail-closes through `fullPreview` (expiry + mask),
///     and `openableURL` allows only http/https,
///   - a locked VM is a no-op for every action (the dispatch guards `!isLocked`).
/// Determinism (the fix-03 bar): scripted fakes, awaitable internal task handles
/// (`pasteGateTask`, `openURLTask`, `detailTask`), zero sleeps/yields/timeouts. Spies
/// record into `var`s the MainActor-isolated callbacks write directly (the existing
/// `onPaste` recorder pattern), so no `@Sendable` box is needed.
@MainActor
final class RowMenuActionTests: XCTestCase {
    // Past-epoch base ON PURPOSE (same rationale as HistoryPanelLockTests): a row
    // expiring after `base` would already be gone against the real wall clock if reload()
    // ever stopped threading the injected clock, failing the visibility preconditions.
    private let base = Date(timeIntervalSince1970: 1_750_000_000)

    // MARK: - Fakes

    /// Mirrors HistoryPanelLockTests.FakeAuthGate: a scripted result and the recorded
    /// reason strings, so a test asserts both the prompt count and the exact reason.
    final class FakeAuthGate: AuthGating, @unchecked Sendable {
        var result: Bool
        private(set) var reasons: [String] = []
        init(result: Bool) { self.result = result }
        func authenticate(reason: String) async -> Bool {
            reasons.append(reason)
            return result
        }
    }

    @MainActor
    final class MutableClock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// Records every (rowID, interval) `onSetTTL` was called with.
    @MainActor
    final class SetTTLSpy {
        private(set) var calls: [(id: UUID, interval: TimeInterval?)] = []
        func record(_ id: UUID, _ interval: TimeInterval?) { calls.append((id, interval)) }
    }

    /// Records every URL `urlOpener` was handed, so no test ever launches a browser.
    @MainActor
    final class URLOpenerSpy {
        private(set) var opened: [URL] = []
        func open(_ url: URL) { opened.append(url) }
    }

    // MARK: - Harness

    /// Builds a VM over a fresh in-memory store wired to the given gate, the clock parked
    /// at `base`, and the menu-action spies (`onCopy`, `onSetTTL`, `urlOpener`, plus the
    /// reused `onPaste`/`onClose`/`onSettingsChange` recorders), returning every piece a
    /// test inspects. The `now`/`scheduleReload` pair is the fix-03 production-mirroring seam.
    private func makeVM(
        gate: AuthGating?,
        settings: AppSettings = .default,
        onPaste: @escaping (UUID, Bool, TransformID?) -> Void = { _, _, _ in },
        onCopy: @escaping (UUID) -> Void = { _ in },
        onSetTTL: @escaping (UUID, TimeInterval?) -> Void = { _, _ in },
        urlOpener: @escaping @MainActor (URL) -> Void = { _ in },
        onClose: @escaping () -> Void = {},
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in }
    ) throws -> (vm: HistoryPanelViewModel, store: ClipStore, query: HistoryQuery, crypto: CryptoBox, clock: MutableClock) {
        let clock = MutableClock(base)
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(
            query: query,
            settings: settings,
            now: { clock.now },
            scheduleReload: { _, _ in AnyCancellable {} },   // no real timer; actions don't depend on it
            authGate: gate,
            onClose: onClose,
            onSettingsChange: onSettingsChange,
            onPaste: onPaste,
            onCopy: onCopy,
            onSetTTL: onSetTTL,
            urlOpener: urlOpener
        )
        return (vm, store, query, crypto, clock)
    }

    @discardableResult
    private func insertTextItem(
        _ text: String,
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        sourceBundleID: String? = nil,
        sourceAppName: String? = nil,
        expiresAt: Date? = nil,
        pinned: Bool = false,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: primaryType,
            sourceBundleID: sourceBundleID,
            sourceAppName: sourceAppName,
            expiresAt: expiresAt,
            pinned: pinned,
            redacted: redacted,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    /// A `.credential`-typed text payload: the masked-shape row the copy/paste gate acts on.
    @discardableResult
    private func insertCredentialItem(
        _ text: String,
        sourceBundleID: String? = nil,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        try await insertTextItem(text, primaryType: .credential, sourceBundleID: sourceBundleID, into: store, crypto: crypto)
    }

    /// A `.link`-typed row whose plain-text payload IS the URL (the shape `openLinkRow`
    /// reads through `fullPreview`). `derivePrimaryType` is bypassed: the stored
    /// `primary_type` column is `.link`, which `recent()`/`fullPreview` read back directly.
    @discardableResult
    private func insertLinkItem(
        _ url: String,
        redacted: Bool = false,
        expiresAt: Date? = nil,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        try await insertTextItem(url, primaryType: .link, redacted: redacted, expiresAt: expiresAt, into: store, crypto: crypto)
    }

    private func gateSettings(
        requireForCredentials: Bool = true,
        previewPaneEnabled: Bool = true
    ) -> AppSettings {
        var s = AppSettings.default
        s.requireTouchIDForCredentials = requireForCredentials
        s.previewPaneEnabled = previewPaneEnabled
        return s
    }

    // MARK: - Dispatch: paste entries

    // 1. `.paste` dispatches to the paste path with the full-format flag.
    func testPerformPasteRoutesToOnPasteFullFormat() async throws {
        var pasted: [(UUID, Bool)] = []
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), onPaste: { id, asPlain, _ in pasted.append((id, asPlain)) })
        let id = try await insertTextItem("plain", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.paste, rowID: id)

        XCTAssertEqual(pasted.count, 1)
        XCTAssertEqual(pasted.first?.0, id)
        XCTAssertEqual(pasted.first?.1, false, "Paste routes as full-format (asPlainText == false)")
    }

    // 2. `.pastePlainText` dispatches with the plain-text flag set.
    func testPerformPastePlainRoutesAsPlainText() async throws {
        var pasted: [(UUID, Bool)] = []
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), onPaste: { id, asPlain, _ in pasted.append((id, asPlain)) })
        let id = try await insertTextItem("plain", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.pastePlainText, rowID: id)

        XCTAssertEqual(pasted.count, 1)
        XCTAssertEqual(pasted.first?.1, true, "Paste as plain text routes asPlainText == true")
    }

    // 3. A locked VM is a no-op for EVERY action: no callback fires, no gate is consulted.
    func testPerformMenuActionWhileLockedNoops() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted = false, copied = false, ttlSet = false, settingsPropagated = false, opened = false, closed = false
        let (vm, store, _, crypto, _) = try makeVM(
            gate: gate,
            onPaste: { _, _, _ in pasted = true },
            onCopy: { _ in copied = true },
            onSetTTL: { _, _ in ttlSet = true },
            urlOpener: { _ in opened = true },
            onClose: { closed = true },
            onSettingsChange: { _ in settingsPropagated = true }
        )
        let id = try await insertLinkItem("https://example.com/", into: store, crypto: crypto)
        await vm.reload()
        vm.setLocked(true)   // also wipes allRows

        for action: RowMenuAction in [.paste, .pastePlainText, .copyWithoutPasting, .togglePin,
                                      .setTTL(.oneHour), .openURL, .neverCaptureFromApp, .showDetails, .delete] {
            vm.performMenuAction(action, rowID: id)
        }
        await vm.pasteGateTask?.value
        await vm.openURLTask?.value
        await vm.detailTask?.value

        XCTAssertFalse(pasted, "locked: no paste")
        XCTAssertFalse(copied, "locked: no copy")
        XCTAssertFalse(ttlSet, "locked: no TTL write")
        XCTAssertFalse(opened, "locked: no URL open")
        XCTAssertFalse(closed, "locked: no panel close")
        XCTAssertFalse(settingsPropagated, "locked: no settings write")
        XCTAssertTrue(gate.reasons.isEmpty, "locked: the gate is never consulted")
    }

    // MARK: - Copy without pasting (the gate parity with paste)

    // 4. A non-secret copy fires onCopy once, unprompted (today's paste parity).
    func testCopyNonSecretFiresOnCopyUnprompted() async throws {
        let gate = FakeAuthGate(result: true)
        var copied: [UUID] = []
        let (vm, store, _, crypto, _) = try makeVM(gate: gate, onCopy: { copied.append($0) })
        let id = try await insertTextItem("ordinary", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.copyWithoutPasting, rowID: id)

        XCTAssertNil(vm.pasteGateTask, "a non-secret copy spawns no gate task")
        XCTAssertEqual(copied, [id], "onCopy fires once, synchronously")
        XCTAssertTrue(gate.reasons.isEmpty, "no prompt for a non-secret copy")
    }

    // 5. A secret copy with the gate on prompts with the COPY reason, then fires onCopy.
    func testCopySecretPromptsWithCopyReason() async throws {
        let gate = FakeAuthGate(result: true)
        var copied: [UUID] = []
        let (vm, store, _, crypto, _) = try makeVM(gate: gate, onCopy: { copied.append($0) })
        let id = try await insertCredentialItem("ghp_copythissecret0000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.copyRow(id: id)
        await vm.pasteGateTask?.value

        XCTAssertEqual(copied, [id], "onCopy fires once on a passing gate")
        XCTAssertEqual(gate.reasons, ["copy a stored credential"], "one prompt, the COPY reason (not the paste reason)")
    }

    // 6. A secret copy with a failing gate never fires onCopy (fail closed).
    func testCopySecretGateFailDoesNotCopy() async throws {
        let gate = FakeAuthGate(result: false)
        var copied = false
        let (vm, store, _, crypto, _) = try makeVM(gate: gate, onCopy: { _ in copied = true })
        let id = try await insertCredentialItem("ghp_nocopy000000000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.copyRow(id: id)
        await vm.pasteGateTask?.value

        XCTAssertFalse(copied, "a failed copy gate never fires onCopy")
        XCTAssertEqual(gate.reasons.count, 1, "the gate was consulted once before any copy")
    }

    // 7. A row revealed THIS session copies without a second prompt (seconds-old grant).
    func testCopyRevealedSecretSkipsSecondPrompt() async throws {
        let gate = FakeAuthGate(result: true)
        var copied = false
        let (vm, store, _, crypto, _) = try makeVM(gate: gate, onCopy: { _ in copied = true })
        let id = try await insertCredentialItem("ghp_revealthencopy000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertEqual(gate.reasons.count, 1, "precondition: revealing prompted once")

        vm.copyRow(id: id)

        XCTAssertNil(vm.pasteGateTask, "a revealed row needs no copy-gate task")
        XCTAssertTrue(copied, "the revealed grant lets the copy fire")
        XCTAssertEqual(gate.reasons.count, 1, "still one prompt total: the reveal covers the copy")
    }

    // 8. With the credential gate OFF, a secret copies unprompted.
    func testCopyGateOffCopiesUnprompted() async throws {
        let gate = FakeAuthGate(result: true)
        var copied = false
        let (vm, store, _, crypto, _) = try makeVM(
            gate: gate,
            settings: gateSettings(requireForCredentials: false),
            onCopy: { _ in copied = true }
        )
        let id = try await insertCredentialItem("ghp_gateoffcopy00000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.copyRow(id: id)

        XCTAssertNil(vm.pasteGateTask, "gate off: no copy-gate task")
        XCTAssertTrue(copied, "gate off: a secret copies directly")
        XCTAssertTrue(gate.reasons.isEmpty, "gate off: no prompt")
    }

    // 9. A secret copy with NO gate injected fails closed: nothing fires.
    func testCopySecretNilGateFailsClosed() async throws {
        var copied = false
        let (vm, store, _, crypto, _) = try makeVM(gate: nil, onCopy: { _ in copied = true })
        let id = try await insertCredentialItem("ghp_nilgatecopy00000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.copyRow(id: id)
        await vm.pasteGateTask?.value   // the task spawns, then returns at the nil-gate guard

        XCTAssertFalse(copied, "a nil gate fails closed: no copy")
    }

    // MARK: - Set TTL

    // 10. `.setTTL` maps each choice to its interval (from now); forever maps to nil.
    func testSetTTLMapsChoiceToInterval() async throws {
        let spy = SetTTLSpy()
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), onSetTTL: { spy.record($0, $1) })
        let id = try await insertTextItem("ttl me", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.setTTL(.oneHour), rowID: id)
        vm.performMenuAction(.setTTL(.forever), rowID: id)

        XCTAssertEqual(spy.calls.count, 2)
        XCTAssertEqual(spy.calls[0].id, id)
        XCTAssertEqual(spy.calls[0].interval, 3600, "1 hour -> 3600s from now")
        XCTAssertNil(spy.calls[1].interval, "Keep forever -> nil (clear the TTL)")
    }

    // MARK: - Never capture from this app

    // 11. Never-capture inserts the row's bundle id into deniedBundleIDs AND propagates
    // through onSettingsChange (the persist + fan-out path the Settings window uses).
    func testNeverCaptureInsertsBundleAndPropagates() async throws {
        var propagated: AppSettings?
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), onSettingsChange: { propagated = $0 })
        let id = try await insertTextItem("from slack", sourceBundleID: "com.tinyspeck.slackmacgap", into: store, crypto: crypto)
        await vm.reload()
        XCTAssertFalse(vm.settings.deniedBundleIDs.contains("com.tinyspeck.slackmacgap"), "precondition: not yet denied")

        vm.performMenuAction(.neverCaptureFromApp, rowID: id)

        XCTAssertTrue(vm.settings.deniedBundleIDs.contains("com.tinyspeck.slackmacgap"),
                      "the bundle is inserted into the live settings")
        XCTAssertEqual(propagated?.deniedBundleIDs.contains("com.tinyspeck.slackmacgap"), true,
                       "the change propagates (persist + fan-out to the capture coordinator)")
    }

    // 12. A row with no source bundle id is a no-op: settings untouched, no propagation.
    func testNeverCaptureWithoutBundleIDNoops() async throws {
        var propagated = false
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), onSettingsChange: { _ in propagated = true })
        let before = vm.settings.deniedBundleIDs
        let id = try await insertTextItem("no source", sourceBundleID: nil, into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.neverCaptureFromApp, rowID: id)

        XCTAssertEqual(vm.settings.deniedBundleIDs, before, "a nil-source row denies nothing")
        XCTAssertFalse(propagated, "no settings write, so no propagation")
    }

    // MARK: - Show details

    // 13. Pane on: Show details just selects; the pane follows selectedID and loads the
    // detail. No peek is opened (the pane IS the surface).
    func testShowDetailsPaneOnSelectsAndLoadsDetail() async throws {
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), settings: gateSettings(previewPaneEnabled: true))
        let other = try await insertTextItem("first", into: store, crypto: crypto)
        let id = try await insertTextItem("detail body", into: store, crypto: crypto)
        await vm.reload()
        vm.select(other)
        await vm.detailTask?.value

        vm.performMenuAction(.showDetails, rowID: id)
        await vm.detailTask?.value

        XCTAssertEqual(vm.selectedID, id, "Show details moves the selection to the row")
        XCTAssertNil(vm.peekedID, "pane on: no peek is opened")
        XCTAssertEqual(vm.detail?.id, id, "the pane loaded the detail for the row")
        XCTAssertEqual(vm.detail?.body, .text("detail body"))
    }

    // 14. Pane off: Show details opens the in-list peek with the detail, and a second
    // invocation keeps it open (idempotent, unlike Space's toggle-close).
    func testShowDetailsPaneOffOpensPeekIdempotently() async throws {
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), settings: gateSettings(previewPaneEnabled: false))
        let id = try await insertTextItem("peek body", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.showDetails, rowID: id)
        await vm.detailTask?.value
        XCTAssertEqual(vm.peekedID, id, "pane off: the peek opens for the row")
        XCTAssertEqual(vm.detail?.id, id)
        XCTAssertEqual(vm.detail?.body, .text("peek body"))

        vm.performMenuAction(.showDetails, rowID: id)   // again: must NOT toggle it closed
        await vm.detailTask?.value
        XCTAssertEqual(vm.peekedID, id, "a second Show details keeps the peek open (idempotent)")
    }

    // MARK: - Open URL

    // 15. Open URL on a link row hands the parsed URL to the opener and closes the panel.
    func testOpenLinkRowOpensURLAndClosesPanel() async throws {
        let opener = URLOpenerSpy()
        var closed = false
        let (vm, store, _, crypto, _) = try makeVM(
            gate: FakeAuthGate(result: true),
            urlOpener: { opener.open($0) },
            onClose: { closed = true }
        )
        let id = try await insertLinkItem("https://example.com/x", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.openURL, rowID: id)
        await vm.openURLTask?.value

        XCTAssertEqual(opener.opened, [URL(string: "https://example.com/x")!], "the opener receives the parsed URL")
        XCTAssertTrue(closed, "Open URL closes the panel (the browser takes focus)")
    }

    // 16. Open URL is a no-op on a non-link row and on a secret-shaped link row: no task,
    // no open. Visibility excludes them; the VM guard backs it up.
    func testOpenLinkRowRejectsNonLinkAndSecretShapedRows() async throws {
        let opener = URLOpenerSpy()
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true), urlOpener: { opener.open($0) })
        let textID = try await insertTextItem("https://looks-like-a-url.example/", into: store, crypto: crypto)
        let secretLinkID = try await insertLinkItem("https://secret.example/", redacted: true, into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.openURL, rowID: textID)
        XCTAssertNil(vm.openURLTask, "a non-link row spawns no Open URL task")

        vm.performMenuAction(.openURL, rowID: secretLinkID)
        XCTAssertNil(vm.openURLTask, "a secret-shaped link spawns no Open URL task")

        XCTAssertTrue(opener.opened.isEmpty, "neither a text row nor a redacted link opens a URL")
    }

    // 17. `openableURL` (pure) allows only http/https (trimmed) and rejects every other
    // scheme and non-URL text: a clipboard string must not fire arbitrary URL handlers.
    func testOpenableURLAllowsOnlyHTTPSchemes() {
        XCTAssertEqual(HistoryPanelViewModel.openableURL(from: "https://example.com/x"),
                       URL(string: "https://example.com/x"))
        XCTAssertEqual(HistoryPanelViewModel.openableURL(from: "http://example.com"),
                       URL(string: "http://example.com"))
        XCTAssertEqual(HistoryPanelViewModel.openableURL(from: "  https://trimmed.example/  "),
                       URL(string: "https://trimmed.example/"), "leading/trailing whitespace is trimmed")
        XCTAssertEqual(HistoryPanelViewModel.openableURL(from: "HTTPS://CAPS.example/"),
                       URL(string: "HTTPS://CAPS.example/"), "the scheme check is case-insensitive")

        for rejected in ["file:///etc/passwd", "javascript:alert(1)", "ssh://host",
                         "mailto:user@example.com", "ftp://host/x", "not a url at all", ""] {
            XCTAssertNil(HistoryPanelViewModel.openableURL(from: rejected),
                         "\(rejected) must not be openable (only http/https)")
        }
    }

    // 18. An expired link row no-ops: fullPreview answers nil through the expiry gate, so
    // the opener is never called even though visibility (model) would show Open URL.
    func testOpenLinkRowExpiredRowNoops() async throws {
        let opener = URLOpenerSpy()
        let (vm, store, _, crypto, clock) = try makeVM(gate: FakeAuthGate(result: true), urlOpener: { opener.open($0) })
        // Expires one minute after base; the row is captured/visible at base...
        let id = try await insertLinkItem("https://expired.example/", expiresAt: base.addingTimeInterval(60), into: store, crypto: crypto)
        await vm.reload()
        // ...but we move the clock PAST the boundary before opening, so the read fails closed.
        clock.now = base.addingTimeInterval(120)

        vm.openLinkRow(id: id)
        await vm.openURLTask?.value

        XCTAssertTrue(opener.opened.isEmpty, "an expired row's fullPreview is nil, so Open URL opens nothing")
    }

    // MARK: - feature-06: Paste with transform (dispatch + the last-transform memory)

    // 19. `.pasteWithTransform(id)` routes through the gated paste seam and reaches onPaste
    // carrying the transform id (so the app can resolve it). A non-secret row delivers
    // synchronously, exactly like a plain paste.
    func testPasteWithTransformRoutesToOnPasteWithID() async throws {
        var pasted: [(UUID, Bool, TransformID?)] = []
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true),
                                                   onPaste: { pasted.append(($0, $1, $2)) })
        let id = try await insertTextItem("transform me", into: store, crypto: crypto)
        await vm.reload()

        vm.performMenuAction(.pasteWithTransform(BuiltinTransform.trimWhitespace.id), rowID: id)

        XCTAssertNil(vm.pasteGateTask, "a non-secret transform paste spawns no gate task")
        XCTAssertEqual(pasted.count, 1, "onPaste fires once")
        XCTAssertEqual(pasted.first?.0, id)
        XCTAssertEqual(pasted.first?.1, false, "a transform paste is full-format mode (asPlainText == false)")
        XCTAssertEqual(pasted.first?.2, BuiltinTransform.trimWhitespace.id, "the transform id rides through the seam")
    }

    // 20. The pick is recorded as the session's last transform (the ⌥⌘↩ memory).
    func testPasteWithTransformRecordsLastTransform() async throws {
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true))
        let id = try await insertTextItem("remember the transform", into: store, crypto: crypto)
        await vm.reload()
        XCTAssertNil(vm.lastTransformID, "precondition: no last transform yet")

        vm.pasteWithTransform(rowID: id, transform: BuiltinTransform.jsonMinify.id)

        XCTAssertEqual(vm.lastTransformID, BuiltinTransform.jsonMinify.id, "the pick becomes the session's last transform")
    }

    // 21. The credential gate STILL runs before a transform paste: a secret-shaped row with
    // the gate on fires onPaste only after a passing auth (the transform never bypasses the
    // gate). This is belt-and-braces alongside the menu hiding the entry for secret rows.
    func testPasteWithTransformSecretRowGatesFirst() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted: [(UUID, Bool, TransformID?)] = []
        let (vm, store, _, crypto, _) = try makeVM(gate: gate, onPaste: { pasted.append(($0, $1, $2)) })
        let id = try await insertCredentialItem("ghp_transformasecret00000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteWithTransform(rowID: id, transform: BuiltinTransform.trimWhitespace.id)
        XCTAssertTrue(pasted.isEmpty, "the paste is deferred behind the auth gate, not fired synchronously")
        await vm.pasteGateTask?.value

        XCTAssertEqual(pasted.count, 1, "onPaste fires once, only after the gate passed")
        XCTAssertEqual(pasted.first?.2, BuiltinTransform.trimWhitespace.id, "the transform id still rides through")
        XCTAssertEqual(gate.reasons, ["paste a stored credential"], "the credential gate ran before the transform paste")
    }

    // 21b. A failing gate on a secret transform paste never reaches onPaste (fail closed):
    // the transform cannot smuggle a credential past the gate.
    func testPasteWithTransformSecretGateFailDoesNotPaste() async throws {
        let gate = FakeAuthGate(result: false)
        var pasted = false
        let (vm, store, _, crypto, _) = try makeVM(gate: gate, onPaste: { _, _, _ in pasted = true })
        let id = try await insertCredentialItem("ghp_nogatebypass000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteWithTransform(rowID: id, transform: BuiltinTransform.trimWhitespace.id)
        await vm.pasteGateTask?.value

        XCTAssertFalse(pasted, "a failed gate never fires onPaste, even for a transform paste")
        XCTAssertEqual(gate.reasons.count, 1, "the gate was consulted once before any paste")
    }

    // 22. The ⌥⌘↩ path: with a seeded lastTransformID, pasteSelected(transform:) threads it
    // through to onPaste (the "paste with last transform" hotkey).
    func testPasteSelectedWithLastTransformPastesThroughIt() async throws {
        var pasted: [(UUID, Bool, TransformID?)] = []
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true),
                                                   onPaste: { pasted.append(($0, $1, $2)) })
        let id = try await insertTextItem("paste with last", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        let last = BuiltinTransform.base64Encode.id

        vm.pasteSelected(asPlainText: false, transform: last)

        XCTAssertEqual(pasted.count, 1, "the ⌥⌘↩ path fires onPaste once")
        XCTAssertEqual(pasted.first?.0, id)
        XCTAssertEqual(pasted.first?.2, last, "the last transform id is threaded through pasteSelected")
    }

    // 23. The lock wipe nils lastTransformID: the ⌥⌘↩ memory is session state, dropped on lock
    // like every other in-memory plaintext holder.
    func testLockWipeClearsLastTransform() async throws {
        let (vm, store, _, crypto, _) = try makeVM(gate: FakeAuthGate(result: true))
        let id = try await insertTextItem("then lock", into: store, crypto: crypto)
        await vm.reload()
        vm.pasteWithTransform(rowID: id, transform: BuiltinTransform.urlDecode.id)
        XCTAssertNotNil(vm.lastTransformID, "precondition: a last transform was recorded")

        vm.setLocked(true)

        XCTAssertNil(vm.lastTransformID, "locking wipes the session's last-transform memory")
    }
}
#endif
