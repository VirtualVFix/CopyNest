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

/// feature-05: the locked-panel state machine, the inline credential reveal, the gated
/// credential paste, and the idle auto-lock, all on a store-backed
/// `HistoryPanelViewModel` with an injected `FakeAuthGate`. The security argument these
/// cases lock in:
///   - auth-before-decrypt: a failed/cancelled gate never reaches the bypass read or the
///     paste callback (asserted by outcome + the recorded prompt count),
///   - locked-implies-wiped: `setLocked(true)` clears EVERY in-memory plaintext holder
///     and cancels every in-flight task (test 1, the wipe-completeness invariant),
///   - the recording mask BEATS the reveal (a revealed secret still hides on-air),
///   - revealed plaintext is bounded: cleared on hide, pruned on reload, never re-populated
///     without a fresh grant,
///   - fail-closed: a nil gate, a false gate, or a lock mid-flight leaves the panel
///     locked / the secret masked / the paste unfired.
/// Determinism (the fix-03 bar): scripted fakes, awaitable internal task handles, an
/// injected clock + scheduler spy, zero sleeps/yields/timeouts. `SystemAuthGate` is never
/// invoked here (it would block on a real auth sheet); it is review + live-pass verified.
@MainActor
final class HistoryPanelLockTests: XCTestCase {
    // Past-epoch base ON PURPOSE (same rationale as HistoryPanelExpiryReloadTests): a row
    // expiring after `base` would already be gone against the real wall clock if reload()
    // ever stopped threading the injected clock, failing the visibility preconditions.
    private let base = Date(timeIntervalSince1970: 1_750_000_000)

    // MARK: - Fakes

    /// Mirrors `FakeSearchIndex`: a scripted result + a recorded list of the reason
    /// strings each `authenticate` was asked with (so a test can assert both the count
    /// and the exact reason). `@unchecked Sendable` to satisfy the `Sendable` protocol;
    /// all access is on the MainActor, where the VM's tasks await it.
    final class FakeAuthGate: AuthGating, @unchecked Sendable {
        var result: Bool
        private(set) var reasons: [String] = []
        init(result: Bool) { self.result = result }
        func authenticate(reason: String) async -> Bool {
            reasons.append(reason)
            return result
        }
    }

    /// A gate whose first `authenticate` call SUSPENDS until the test releases it, so a
    /// second in-flight `requestUnlock` can be observed colliding with the first. The
    /// release returns `result` to the suspended caller. `@unchecked Sendable` with all
    /// access on the MainActor.
    final class BlockingAuthGate: AuthGating, @unchecked Sendable {
        var result: Bool
        private(set) var callCount = 0
        private var continuation: CheckedContinuation<Bool, Never>?
        init(result: Bool) { self.result = result }

        func authenticate(reason: String) async -> Bool {
            callCount += 1
            return await withCheckedContinuation { continuation = $0 }
        }

        /// True once the first call has suspended (so the test knows the gate is parked).
        var isWaiting: Bool { continuation != nil }

        func release() {
            let c = continuation
            continuation = nil
            c?.resume(returning: result)
        }
    }

    /// A `RevealBypassing` whose `revealContentBypassingMask` SUSPENDS until the test releases it,
    /// so a reveal can be observed genuinely parked mid-DECRYPT (as opposed to `BlockingAuthGate`,
    /// which parks mid-AUTH). Mirrors `HistoryPanelSearchTests.BlockingSearchIndex`. `@MainActor`,
    /// all access on the main actor where the VM's revealTask awaits it.
    @MainActor
    final class BlockingRevealBypass: RevealBypassing, @unchecked Sendable {
        var result: String?
        private var continuation: CheckedContinuation<String?, Never>?
        var isWaiting: Bool { continuation != nil }
        init(result: String? = nil) { self.result = result }
        func revealContentBypassingMask(for id: UUID, now: Date) async -> String? {
            await withCheckedContinuation { continuation = $0 }
        }
        func release() {
            let c = continuation
            continuation = nil
            c?.resume(returning: result)
        }
    }

    /// A multi-slot gate: appends every in-flight call's continuation to an array instead of
    /// holding just one, so two OVERLAPPING `authenticate` calls (e.g. a reveal's and a
    /// different row's gated-paste, which live in separate task slots) can both be parked at
    /// once and released individually by index. `BlockingAuthGate` above holds a single
    /// continuation and would silently drop the first of two such calls. `@unchecked
    /// Sendable` with all access on the MainActor.
    final class QueueingAuthGate: AuthGating, @unchecked Sendable {
        var result: Bool
        private var continuations: [CheckedContinuation<Bool, Never>] = []
        init(result: Bool) { self.result = result }

        func authenticate(reason: String) async -> Bool {
            await withCheckedContinuation { continuations.append($0) }
        }

        /// How many calls are currently parked, waiting to be released.
        var waitingCount: Int { continuations.count }

        /// Resolves the call at `index` (FIFO order: the first call parked is index 0).
        func release(_ index: Int) {
            let c = continuations.remove(at: index)
            c.resume(returning: result)
        }
    }

    /// Thread-safe recording spy for the `AppLogging` seam (feature-16), so a reveal test can assert
    /// the SHAPE of the security line and prove no clipboard content leaked. A local twin of the Core
    /// test target's RecordingAppLog (test doubles don't cross test-target boundaries). `@unchecked
    /// Sendable`; the VM's reveal task awaits it off the MainActor.
    final class RecordingAppLog: AppLogging, @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [LogEntry] = []

        func log(_ level: LogLevel, category: String, _ message: String) {
            lock.lock()
            defer { lock.unlock() }
            storage.append(LogEntry(timestamp: Date(), level: level, category: category, source: .app, message: message))
        }

        var entries: [LogEntry] {
            lock.lock()
            defer { lock.unlock() }
            return storage
        }
    }

    // MARK: - Scheduler spy (idle auto-lock arming), mirrors HistoryPanelExpiryReloadTests

    @MainActor
    final class MutableClock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    @MainActor
    final class ExpirySchedulerSpy {
        private(set) var scheduledDates: [Date] = []
        private(set) var cancelCount = 0
        private var pending: (@MainActor () async -> Void)?
        var hasPending: Bool { pending != nil }

        func schedule(_ fireAt: Date, _ action: @escaping @MainActor () async -> Void) -> AnyCancellable {
            scheduledDates.append(fireAt)
            pending = action
            return AnyCancellable { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.cancelCount += 1
                    self.pending = nil
                }
            }
        }

        func fire() async {
            guard let action = pending else { return XCTFail("nothing scheduled") }
            pending = nil
            await action()
        }
    }

    // MARK: - Harness

    /// Builds a VM over a fresh in-memory store wired to the given gate, the clock parked
    /// at `base`, and the scheduler spy, returning every piece a test inspects. The
    /// `now`/`scheduleReload` pair is the production-mirroring seam (fix-03).
    private func makeVM(
        gate: AuthGating?,
        settings: AppSettings = .default,
        onUnlock: @escaping () -> Void = {},
        onIdleLock: @escaping () -> Void = {},
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in },
        appLog: AppLogging? = nil,
        revealBypass: RevealBypassing? = nil
    ) throws -> (
        vm: HistoryPanelViewModel, store: ClipStore, query: HistoryQuery,
        crypto: CryptoBox, clock: MutableClock, spy: ExpirySchedulerSpy
    ) {
        let clock = MutableClock(base)
        let spy = ExpirySchedulerSpy()
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(
            query: query,
            settings: settings,
            now: { clock.now },
            scheduleReload: { spy.schedule($0, $1) },
            authGate: gate,
            revealBypass: revealBypass,
            onPaste: { id, asPlain, _ in onPaste(id, asPlain) },
            onUnlock: onUnlock,
            onIdleLock: onIdleLock,
            appLog: appLog
        )
        return (vm, store, query, crypto, clock, spy)
    }

    @discardableResult
    private func insertTextItem(
        _ text: String,
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        labels: Set<ClassifierLabel> = [],
        expiresAt: Date? = nil,
        pinned: Bool = false,
        maskStyle: SecretMaskStyle? = nil,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        // feature-17: mirrors CaptureCoordinator's write policy so a test can exercise
        // `rowMaskFragments` end to end. `maskStyle` non-nil computes the SAME
        // storedFragments a live capture under that style would have written.
        let stored = maskStyle.flatMap { SecretMaskPolicy.storedFragments(text: text, style: $0) }
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: primaryType,
            expiresAt: expiresAt,
            pinned: pinned,
            redacted: redacted,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            classifierLabels: labels,
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            charCount: maskStyle != nil ? text.count : nil,
            maskHead: stored?.head,
            maskTail: stored?.tail
        )
        try await store.insert(item)
        return item.id
    }

    /// A `.credential`-typed text payload (the masked-shape row the reveal/paste-gate
    /// flows act on). Same shape the HistoryQuery credential tests use.
    @discardableResult
    private func insertCredentialItem(
        _ text: String,
        expiresAt: Date? = nil,
        pinned: Bool = false,
        maskStyle: SecretMaskStyle? = nil,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        try await insertTextItem(text, primaryType: .credential, expiresAt: expiresAt, pinned: pinned,
                                 maskStyle: maskStyle, into: store, crypto: crypto)
    }

    private func makeRow(
        id: UUID = UUID(),
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        preview: String = "x",
        fileName: String? = nil
    ) -> HistoryRow {
        HistoryRow(
            id: id, primaryType: primaryType, sourceBundleID: nil, sourceAppName: nil,
            capturedAt: Date(), expiresAt: nil, pinned: false, redacted: redacted,
            byteSize: 0, preview: preview, labels: [], fileName: fileName
        )
    }

    private func detail(id: UUID = UUID(), body: ItemDetail.Body) -> ItemDetail {
        ItemDetail(
            id: id, body: body, formats: [], sourceAppName: nil, sourceBundleID: nil,
            capturedAt: base, expiresAt: nil, byteSize: 0
        )
    }

    /// Inserts an image item so a thumbnail-cache test has a non-text row. Mirrors
    /// `HistoryPanelViewModelTests.insertImageItem`; duplicated here because `private` helpers
    /// don't cross file boundaries even within the same test target.
    @discardableResult
    private func insertImageItem(
        into store: ClipStore,
        crypto: CryptoBox,
        bytes: Data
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

    /// Real, decodable PNG bytes (a small solid swatch) so `thumbnail(for:)` produces and
    /// caches a thumbnail. Mirrors `HistoryPanelViewModelTests.realPNGBytes`.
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

    private func credentialSettings(
        requireForCredentials: Bool = true,
        quickStrip: Bool = false,
        idleSeconds: Int = 300,
        secretMaskStyle: SecretMaskStyle = .hideAll
    ) -> AppSettings {
        var s = AppSettings.default
        s.requireTouchIDForCredentials = requireForCredentials
        s.quickStripMode = quickStrip
        s.idleLockSeconds = idleSeconds
        s.secretMaskStyle = secretMaskStyle
        return s
    }

    // MARK: - Lock and unlock

    // 1. THE wipe-completeness test: setLocked(true) drops EVERY in-memory plaintext
    // holder the VM owns. Seed every holder, lock, assert each is empty.
    func testSetLockedWipesEveryPlaintextHolder() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(
            gate: FakeAuthGate(result: true),
            settings: credentialSettings(secretMaskStyle: .showTail)
        )
        let plain = try await insertTextItem("a note", into: store, crypto: crypto)
        let secret = try await insertCredentialItem(
            "ghp_secrettokenvalue00000000000000000000", maskStyle: .showTail, into: store, crypto: crypto
        )
        await vm.reload()

        // Seed a detail, a peek, a reveal, a search needle, and a selection.
        vm.peekedID = plain
        vm.detail = detail(id: plain, body: .text("a note"))
        vm.selectedID = plain
        vm.searchText = "needle"
        vm.toggleReveal(rowID: secret)
        await vm.revealTask?.value
        XCTAssertEqual(vm.revealedContent.count, 1, "precondition: a credential was revealed")
        XCTAssertFalse(vm.rows.isEmpty, "precondition: rows are populated")
        // feature-17: fragments are ordinary row metadata now (no VM map); the precondition is
        // that rowMaskFragments renders something for the secret row WHILE unlocked.
        let secretRow = vm.rows.first(where: { $0.id == secret })!
        XCTAssertNotNil(vm.rowMaskFragments(secretRow), "precondition: fragments render (style != hideAll)")

        vm.setLocked(true)

        XCTAssertTrue(vm.isLocked)
        XCTAssertNil(vm.detail, "detail wiped")
        XCTAssertNil(vm.peekedID, "peekedID wiped")
        XCTAssertTrue(vm.rows.isEmpty, "rows wiped")
        XCTAssertTrue(vm.revealedContent.isEmpty, "revealedContent wiped")
        XCTAssertNil(vm.rowMaskFragments(secretRow),
                     "rowMaskFragments must return nil once locked, defense in depth (R6.2)")
        XCTAssertEqual(vm.searchText, "", "searchText (a typed needle can be sensitive) wiped")
        XCTAssertNil(vm.selectedID, "selectedID wiped")
        XCTAssertEqual(vm.count(for: .all), 0, "searchMatchedRows wiped")
    }

    // 2. An in-flight detail load cannot repopulate a wiped field: lock cancels it first.
    func testLockCancelsInFlightDetailLoad() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        let id = try await insertTextItem("detail body", into: store, crypto: crypto)
        await vm.reload()

        vm.select(id)                 // starts a detail load
        let task = vm.detailTask
        vm.setLocked(true)            // cancels it before it can publish
        await task?.value

        XCTAssertNil(vm.detail, "a late detail result cannot repopulate a wiped field")
        XCTAssertTrue(vm.isLocked)
    }

    // 3. A locked onAppear does NOT reload: nothing decrypts until auth (ux #9).
    func testOnAppearWhileLockedDoesNotReload() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true))
        try await insertTextItem("hidden until auth", into: store, crypto: crypto)
        vm.setLocked(true)

        vm.onAppear()                 // locked: must not Task { reload() }
        await Task.yield()            // give any erroneously-spawned reload a chance to run

        XCTAssertTrue(vm.rows.isEmpty, "a locked onAppear must not decrypt or populate rows")
    }

    // 3b. A direct reload() on a locked VM stays empty: the capture-tick path
    // (refreshPanelIfNeeded) calls reload() straight, bypassing onAppear's guard, so the
    // guard must live in reload() or decrypted previews leak behind the lock screen.
    func testReloadWhileLockedStaysEmpty() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true))
        try await insertTextItem("must not surface", into: store, crypto: crypto)
        vm.setLocked(true)

        await vm.reload()             // the capture-tick path, bypassing onAppear

        XCTAssertTrue(vm.rows.isEmpty, "a locked reload must not decrypt or populate rows")
        XCTAssertEqual(vm.count(for: .all), 0, "a locked reload leaves the matched set empty")
    }

    // 4. A locked open forces full mode: the strip never renders locked cells.
    func testRequestOpenWhileLockedForcesFullMode() throws {
        let (vm, _, _, _, _, _) = try makeVM(gate: FakeAuthGate(result: true),
                                             settings: credentialSettings(quickStrip: true))
        vm.setLocked(true)
        vm.requestOpen()
        XCTAssertEqual(vm.displayMode, .full, "a locked panel presents the lock screen in full mode, never the strip")
    }

    // 5. A passing gate unlocks, reloads, restores the settings mode, and fires onUnlock once.
    func testUnlockSuccessReloadsAndRestoresMode() async throws {
        let gate = FakeAuthGate(result: true)
        var unlockCount = 0
        let (vm, store, _, crypto, _, _) = try makeVM(
            gate: gate,
            settings: credentialSettings(quickStrip: true),   // a strip user
            onUnlock: { unlockCount += 1 }
        )
        try await insertTextItem("now visible", into: store, crypto: crypto)
        vm.setLocked(true)

        vm.requestUnlock()
        let task = vm.unlockTask           // capture before await: defer self-clears it
        await task?.value

        XCTAssertFalse(vm.isLocked, "a passing gate unlocks")
        XCTAssertFalse(vm.rows.isEmpty, "unlock reloads the now-visible rows")
        XCTAssertEqual(vm.displayMode, .strip, "unlock restores the strip user's mode")
        XCTAssertEqual(unlockCount, 1, "onUnlock fires exactly once")
        XCTAssertEqual(gate.reasons, ["unlock your clipboard history"], "one prompt, the unlock reason")
    }

    // 6. A failing gate keeps the panel locked and empty; onUnlock never fires.
    func testUnlockFailureStaysLockedAndEmpty() async throws {
        let gate = FakeAuthGate(result: false)
        var unlockCount = 0
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, onUnlock: { unlockCount += 1 })
        try await insertTextItem("stays hidden", into: store, crypto: crypto)
        vm.setLocked(true)

        vm.requestUnlock()
        let task = vm.unlockTask
        await task?.value

        XCTAssertTrue(vm.isLocked, "a failing gate keeps the panel locked")
        XCTAssertTrue(vm.rows.isEmpty, "no decrypt on a failed unlock")
        XCTAssertEqual(unlockCount, 0, "onUnlock never fires on failure")
        XCTAssertEqual(gate.reasons.count, 1, "the gate was consulted exactly once")
    }

    // 7. A nil gate fails closed: the panel stays locked, no crash.
    func testUnlockWithNilGateFailsClosed() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil)
        try await insertTextItem("hidden", into: store, crypto: crypto)
        vm.setLocked(true)

        vm.requestUnlock()
        let task = vm.unlockTask
        await task?.value

        XCTAssertTrue(vm.isLocked, "a nil gate fails closed: stays locked")
        XCTAssertTrue(vm.rows.isEmpty)
    }

    // 8. requestUnlock on an UNLOCKED VM is a no-op (no prompt).
    func testUnlockNoopsWhenNotLocked() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, _, _, _, _, _) = try makeVM(gate: gate)
        XCTAssertFalse(vm.isLocked)

        vm.requestUnlock()
        await vm.unlockTask?.value

        XCTAssertTrue(gate.reasons.isEmpty, "an unlocked VM never prompts")
    }

    // 9. Two requestUnlock calls while the first is in flight prompt the gate ONCE: the
    // unlockTask == nil guard rejects the second (a second ⌥⌘V must not stack prompts).
    func testSecondUnlockWhileInFlightPromptsOnce() async throws {
        let gate = BlockingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        try await insertTextItem("row", into: store, crypto: crypto)
        vm.setLocked(true)

        vm.requestUnlock()
        let task = vm.unlockTask
        // Spin (no sleep) until the first call has reached and suspended inside the gate.
        while !gate.isWaiting { await Task.yield() }

        vm.requestUnlock()                 // collides with the in-flight task: must be dropped
        XCTAssertEqual(gate.callCount, 1, "the second unlock is rejected while one is in flight")

        gate.release()
        await task?.value

        XCTAssertEqual(gate.callCount, 1, "still exactly one prompt after the first completes")
        XCTAssertFalse(vm.isLocked, "the single in-flight unlock succeeded")
    }

    // MARK: - Reveal

    // 10. A passing gate stores the secret's plaintext under its id, with the reveal reason.
    func testRevealAuthPassStoresPlaintext() async throws {
        let gate = FakeAuthGate(result: true)
        let token = "ghp_revealthissecret0000000000000000000"
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem(token, into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value

        XCTAssertEqual(vm.revealedContent[id], token, "a passing gate reveals the exact secret text")
        XCTAssertEqual(gate.reasons, ["reveal a stored credential"], "one prompt, the reveal reason")
    }

    // 10b. The reveal is a security event and must be logged (feature-16), metadata only. Inject a
    // recording AppLog, drive the reveal-success path, and assert exactly one "Revealed a credential"
    // security line carrying NO content: not the decrypted token, not its length, not the row id.
    func testRevealCredentialLogsSecurityEventWithoutContent() async throws {
        let gate = FakeAuthGate(result: true)
        let appLog = RecordingAppLog()
        let token = "ghp_logmustnotleak0000000000000000000000"
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, appLog: appLog)
        let id = try await insertCredentialItem(token, into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertEqual(vm.revealedContent[id], token, "precondition: the reveal succeeded")

        let security = appLog.entries.filter { $0.category == "security" }
        XCTAssertEqual(security.map(\.message), ["Revealed a credential"],
                       "exactly one metadata-only security line records the sanctioned reveal")
        XCTAssertEqual(security.first?.level, .info)
        for entry in appLog.entries {
            XCTAssertFalse(entry.message.contains(token), "no decrypted content may reach the log line")
            XCTAssertFalse(entry.message.contains(id.uuidString), "no row id in the reveal record")
        }
    }

    // 11. A failing gate reveals nothing: auth precedes the read, so a fail means no decrypt.
    func testRevealAuthFailStoresNothing() async throws {
        let gate = FakeAuthGate(result: false)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_neverrevealed00000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value

        XCTAssertNil(vm.revealedContent[id], "a failed gate reveals nothing (auth precedes the bypass read)")
        XCTAssertEqual(gate.reasons.count, 1, "the gate was consulted exactly once, before any decrypt")
    }

    // 12. A plain (non-secret) row has nothing to reveal: zero prompts, no entry (shape guard).
    func testRevealNonSecretRowNoPromptNoEntry() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertTextItem("ordinary text", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value

        XCTAssertNil(vm.revealedContent[id], "a non-secret row has nothing to reveal")
        XCTAssertTrue(gate.reasons.isEmpty, "the shape guard short-circuits before any prompt")
    }

    // 13. Hide is instant and unprompted: reveal (1 prompt), toggle off, dict empty, still 1 prompt.
    func testHideRevealIsInstantAndUnprompted() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_toggleme0000000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[id], "revealed once")
        XCTAssertEqual(gate.reasons.count, 1)

        vm.toggleReveal(rowID: id)         // hide: instant, no task, no prompt
        XCTAssertNil(vm.revealedContent[id], "the second toggle re-masks")
        XCTAssertEqual(gate.reasons.count, 1, "hiding never prompts")
    }

    // 14. With the credential gate OFF, the explicit eye click is the consent: no prompt.
    func testRevealWithoutGateRequirementSkipsPrompt() async throws {
        let gate = FakeAuthGate(result: true)
        let token = "ghp_gateoffsecret000000000000000000000"
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, settings: credentialSettings(requireForCredentials: false))
        let id = try await insertCredentialItem(token, into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value

        XCTAssertEqual(vm.revealedContent[id], token, "gate off: the eye click reveals directly")
        XCTAssertTrue(gate.reasons.isEmpty, "gate off: no prompt")
    }

    // 15. Panel hide clears revealed plaintext (the ux #8 re-mask-on-close rule).
    func testPanelDidHideClearsRevealed() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_remaskonclose00000000000000000000000", into: store, crypto: crypto)
        await vm.reload()
        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[id], "precondition: revealed")

        vm.panelDidHide()

        XCTAssertTrue(vm.revealedContent.isEmpty, "revealed plaintext re-masks when the panel closes")
    }

    // 16. A reveal on a LOCKED VM is a no-op: zero prompts, no entry.
    func testRevealWhileLockedNoops() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_lockedout0000000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()
        vm.setLocked(true)                 // wipes allRows too

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value

        XCTAssertNil(vm.revealedContent[id], "a locked VM reveals nothing")
        XCTAssertTrue(gate.reasons.isEmpty, "a locked reveal never prompts")
    }

    // 16b. fix-09 #4: revealing a SECOND secret re-masks the first -- only one secret is ever
    // revealed at once, not an additive map.
    func testRevealingSecondSecretReMasksFirst() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let first = try await insertCredentialItem("ghp_firstsecret000000000000000000000000", into: store, crypto: crypto)
        let second = try await insertCredentialItem("ghp_secondsecret00000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: first)
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[first], "precondition: the first secret is revealed")

        vm.toggleReveal(rowID: second)
        await vm.revealTask?.value

        XCTAssertNil(vm.revealedContent[first], "revealing a second secret re-masks the first")
        XCTAssertEqual(vm.revealedContent[second], "ghp_secondsecret00000000000000000000000",
                       "the second secret is revealed")
        XCTAssertEqual(vm.revealedContent.count, 1, "only one secret is ever revealed at a time")
    }

    // 16c. fix-09 follow-up: pressing the eye (show OR hide) also moves the selection to that
    // row, so keyboard focus follows the row the user is acting on. On the reveal path the
    // selection moves at once (on press, not after auth resolves), so the row highlights while
    // the auth sheet is up; the hide path is instant and follows too. A pure view-state change:
    // selecting never reveals content (the detail re-derives through the masked Core gate).
    func testToggleRevealMovesSelectionToTheRow() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let plain = try await insertTextItem("ordinary note", into: store, crypto: crypto)
        let secret = try await insertCredentialItem("ghp_focusfollowsrow00000000000000000000", into: store, crypto: crypto)
        await vm.reload()
        vm.select(plain)
        XCTAssertEqual(vm.selectedID, plain, "precondition: another row is selected")

        vm.toggleReveal(rowID: secret)
        XCTAssertEqual(vm.selectedID, secret, "pressing the eye focuses its row immediately, before auth resolves")
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[secret], "the reveal itself still lands")

        vm.select(plain)
        vm.toggleReveal(rowID: secret)         // hide: instant, unprompted
        XCTAssertEqual(vm.selectedID, secret, "pressing hide focuses its row too")
        XCTAssertNil(vm.revealedContent[secret], "the hide still re-masks")
    }

    // 16d. The focus-follow does NOT fire on the no-op paths: a non-secret row (no eye is
    // rendered; a stray ⌘R must not yank selection) and a locked VM leave the selection alone.
    func testToggleRevealNoOpPathsLeaveSelectionAlone() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let a = try await insertTextItem("row a", into: store, crypto: crypto)
        let b = try await insertTextItem("row b", into: store, crypto: crypto)
        await vm.reload()
        vm.select(a)

        vm.toggleReveal(rowID: b)              // non-secret: nothing to reveal
        XCTAssertEqual(vm.selectedID, a, "a no-op reveal on a non-secret row moves no focus")

        vm.toggleReveal(rowID: UUID())         // unknown id: the row-exists guard short-circuits
        XCTAssertEqual(vm.selectedID, a, "an unknown row id moves no focus")

        vm.setLocked(true)                     // wipes selection with the rest
        vm.toggleReveal(rowID: b)
        XCTAssertNil(vm.selectedID, "a locked toggle changes nothing")
    }

    // 17. A reload prunes revealed entries for rows that departed (expired/deleted), so no
    // orphaned plaintext outlives its row.
    func testReloadPrunesRevealedForDepartedRows() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_willdepart0000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()
        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[id], "precondition: revealed")

        try await store.delete(id: id)     // the row is gone from the store
        await vm.reload()                  // recent() no longer returns it

        XCTAssertTrue(vm.revealedContent.isEmpty, "a departed row leaves no orphaned revealed plaintext")
    }

    // MARK: - Display shims

    // 18. The revealedText slot wins over the credential mask: a revealed secret renders text.
    func testMaskedDisplayRevealedTextWins() {
        let row = makeRow(primaryType: .credential, preview: "sk-secret")
        XCTAssertEqual(maskedDisplay(for: row, isMasked: false, revealedText: "the-secret"),
                       .text("the-secret"),
                       "a revealed secret renders its plaintext through the slot")
    }

    // 19. The recording mask BEATS the reveal on BOTH shims: a revealed secret still hides on-air.
    func testRecordingMaskTrumpsReveal() {
        let row = makeRow(primaryType: .credential, preview: "sk-secret")
        if case .text = maskedDisplay(for: row, isMasked: true, revealedText: "the-secret") {
            XCTFail("recording mask must beat the reveal on the row shim")
        }
        let d = detail(body: .text("plain"))
        if case .text = detailDisplay(for: d, isMasked: true, revealedText: "the-secret") {
            XCTFail("recording mask must beat the reveal on the detail shim")
        }
    }

    // 20. The detail shim's revealedText slot wins over a masked body.
    func testDetailDisplayRevealedTextWins() {
        let d = detail(body: .masked)
        XCTAssertEqual(detailDisplay(for: d, isMasked: false, revealedText: "revealed-body"),
                       .text("revealed-body"),
                       "a revealed secret renders its plaintext through the detail slot")
    }

    // 20f. feature-17: the recording mask BEATS a partial-identification fragment too -- passing
    // a real fragment alongside isMasked: true must still render the neutral clamp with NO
    // head/tail, on both shims. "Recording never consumes fragments or charCount" (Decision 5).
    func testRecordingMaskTrumpsFragments() {
        let row = makeRow(primaryType: .credential, preview: "")
        let fragments = MaskFragments(head: "1234", tail: "6789")
        let rowSpec = maskedDisplay(for: row, isMasked: true, fragments: fragments)
        XCTAssertEqual(rowSpec, .masked(count: 16), "recording ignores fragments entirely")

        let d = detail(body: .masked)
        let detailSpec = detailDisplay(for: d, isMasked: true, fragments: fragments)
        XCTAssertEqual(detailSpec, .masked(count: 16), "recording ignores fragments on the detail shim too")
    }

    // MARK: - fix-25: the detail pane's masked body renders a count-free constant, never "N characters"
    //
    // The detail shim `detailDisplay` must render the constant 16-glyph mask for a masked body and
    // never disclose the row's real count. The durable pin OMITS the `realCount`/`realSize`
    // arguments fix-25 deletes, so it COMPILES and stays GREEN before and after. The DetailPaneView
    // "N characters" caption and `secretCharCountLine` themselves are deleted by fix-25 (see the
    // inventory), so no durable pin can reference them directly -- this pins the shim they were fed
    // from instead.

    // DURABLE (green today AND after fix-25): a masked detail body renders the constant 16 mask.
    func testFix25DetailShimMaskedBodyIsConstantCountFree() {
        let d = detail(body: .masked)
        XCTAssertEqual(detailDisplay(for: d, isMasked: false), .masked(count: 16),
                       "a masked detail body renders the neutral constant mask, carrying no length")
    }

    // 20b. An unmasked image row shows the image (a thumbnail), not "(empty)" text.
    func testMaskedDisplayImageRowShowsImage() {
        let row = makeRow(primaryType: .image, preview: "")
        XCTAssertEqual(maskedDisplay(for: row, isMasked: false), .image)
    }

    // 20c. SECURITY: a redacted image row masks (never .image), and the recording mask hides it.
    func testMaskedDisplayImageRowMasksWhenRedactedOrRecording() {
        let redactedImage = makeRow(primaryType: .image, redacted: true, preview: "")
        XCTAssertEqual(maskedDisplay(for: redactedImage, isMasked: false), .masked(count: 16),
                       "a redacted image masks, never previews")
        let plainImage = makeRow(primaryType: .image, preview: "")
        if case .image = maskedDisplay(for: plainImage, isMasked: true) {
            XCTFail("the recording mask must hide an image row")
        }
    }

    // 20d. The detail shim routes an image body to .image, and the recording mask hides it.
    func testDetailDisplayImageBody() {
        let d = detail(body: .image(Data("png".utf8)))
        XCTAssertEqual(detailDisplay(for: d, isMasked: false), .image)
        if case .image = detailDisplay(for: d, isMasked: true) {
            XCTFail("the recording mask must hide an image detail body")
        }
    }

    // 20e. The image display name (fix #9): the stored filename when present, else "Image".
    func testImageDisplayNameUsesFileNameElseFallback() {
        XCTAssertEqual(imageDisplayName(for: makeRow(primaryType: .image, preview: "", fileName: "shot.png")),
                       "shot.png")
        XCTAssertEqual(imageDisplayName(for: makeRow(primaryType: .image, preview: "", fileName: nil)),
                       "Image", "an unnamed image falls back to a generic label")
    }

    // MARK: - feature-17 (2026-07-05 revision): rowMaskFragments -- fragments as row metadata

    // Fragments are ordinary `HistoryRow` columns now (`maskHead`/`maskTail`), derived on demand
    // by `rowMaskFragments`, never fetched, cached, or decrypted by the VM. So there is no more
    // fetch-task/map lifecycle to pin (R5); these tests instead pin `rowMaskFragments`'s own
    // gates (style, locked, recording) directly.

    // 22. hideAll never renders a fragment, even when the row carries stored columns (a defensive
    // belt: capture itself never writes columns under hideAll, R2.2, but render re-derives too).
    func testRowMaskFragmentsNilWhenStyleIsHideAll() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil, settings: credentialSettings(secretMaskStyle: .hideAll))
        let id = try await insertCredentialItem("ghp_hideallstyle00000000000000000000000", maskStyle: .showTail,
                                                into: store, crypto: crypto)
        await vm.reload()
        let row = vm.rows.first(where: { $0.id == id })!

        XCTAssertNil(vm.rowMaskFragments(row), "hideAll must never render a fragment")
    }

    // 23. A visible secret-shaped row renders its stored fragment when the style opts in.
    func testRowMaskFragmentsRendersForVisibleSecretRowWhenStyleOptsIn() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil, settings: credentialSettings(secretMaskStyle: .showTail))
        let id = try await insertCredentialItem("ghp_showtailstyle0000000000000000000000", maskStyle: .showTail,
                                                into: store, crypto: crypto)
        await vm.reload()
        let row = vm.rows.first(where: { $0.id == id })!

        XCTAssertEqual(vm.rowMaskFragments(row)?.tail, "000", "the tail fragment renders for the visible secret row")
    }

    // 24. A non-secret row never carries stored columns (capture's write policy, R2.3), so
    // rowMaskFragments has nothing to derive from.
    func testRowMaskFragmentsNilForNonSecretRow() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil, settings: credentialSettings(secretMaskStyle: .showTail))
        let id = try await insertTextItem("an ordinary note", into: store, crypto: crypto) // no maskStyle: no columns
        await vm.reload()
        let row = vm.rows.first(where: { $0.id == id })!

        XCTAssertNil(vm.rowMaskFragments(row), "a plain text row carries no stored fragment to render")
    }

    // 25. A locked VM never renders a fragment: defense in depth, since a locked panel holds no
    // rows to begin with (setLocked(true) wipes rows/allRows).
    func testRowMaskFragmentsNilWhenLocked() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil, settings: credentialSettings(secretMaskStyle: .showTail))
        let id = try await insertCredentialItem("ghp_lockedstyle00000000000000000000000", maskStyle: .showTail,
                                                into: store, crypto: crypto)
        await vm.reload()
        let row = vm.rows.first(where: { $0.id == id })!
        XCTAssertNotNil(vm.rowMaskFragments(row), "precondition: fragments render while unlocked")

        vm.setLocked(true)

        XCTAssertNil(vm.rowMaskFragments(row), "a locked VM must never render a fragment")
    }

    // 26. A live recording never renders a fragment, even with a non-hideAll style: the shim's
    // recording branch never consumes fragments anyway, but rowMaskFragments itself also refuses.
    func testRowMaskFragmentsNilWhenRecording() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil, settings: credentialSettings(secretMaskStyle: .showTail))
        let id = try await insertCredentialItem("ghp_recordingstyle000000000000000000000", maskStyle: .showTail,
                                                into: store, crypto: crypto)
        await vm.reload()
        let row = vm.rows.first(where: { $0.id == id })!
        XCTAssertNotNil(vm.rowMaskFragments(row), "precondition: fragments render before recording started")

        vm.isMaskedForRecording = true

        XCTAssertNil(vm.rowMaskFragments(row), "a live recording must never render a fragment")
    }

    // 27. Because fragments are derived on demand (no cache), a style change takes effect
    // IMMEDIATELY, with no reload needed -- a strict improvement over the old decrypt-and-cache
    // architecture, where a settings flip alone triggered no re-fetch.
    func testRowMaskFragmentsReflectsStyleChangeImmediatelyWithoutReload() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil, settings: credentialSettings(secretMaskStyle: .hideAll))
        // n >= 16 so the SAME stored superset (head4+tail4) serves every style retroactively.
        let id = try await insertCredentialItem("ghp_flipstylexxxx0000000000000000000000", maskStyle: .showEnds,
                                                into: store, crypto: crypto)
        await vm.reload()
        let row = vm.rows.first(where: { $0.id == id })!
        XCTAssertNil(vm.rowMaskFragments(row), "precondition: hideAll renders nothing")

        var toTail = vm.settings
        toTail.secretMaskStyle = .showTail
        vm.settings = toTail

        XCTAssertEqual(vm.rowMaskFragments(row)?.tail, "000",
                       "the style flip renders immediately from the SAME stored columns, no reload needed")
    }

    // MARK: - Gated paste

    // 21. A credential paste with the gate on fires onPaste only after a passing auth.
    func testCredentialPasteGatePassFiresOnPaste() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted: [(UUID, Bool)] = []
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, onPaste: { pasted.append(($0, $1)) })
        let id = try await insertCredentialItem("ghp_pastethissecret0000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)
        await vm.pasteGateTask?.value

        XCTAssertEqual(pasted.count, 1, "onPaste fires once on a passing gate")
        XCTAssertEqual(pasted.first?.0, id)
        XCTAssertEqual(gate.reasons, ["paste a stored credential"], "one prompt, the paste reason")
    }

    // 22. A credential paste with a failing gate never reaches onPaste.
    func testCredentialPasteGateFailDoesNotPaste() async throws {
        let gate = FakeAuthGate(result: false)
        var pasted = false
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, onPaste: { _, _ in pasted = true })
        let id = try await insertCredentialItem("ghp_nopaste00000000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)
        await vm.pasteGateTask?.value

        XCTAssertFalse(pasted, "a failed paste gate never fires onPaste")
        XCTAssertEqual(gate.reasons.count, 1, "the gate was consulted once before any paste")
    }

    // 23. A non-secret paste is unprompted and fires synchronously (today's behavior intact).
    func testNonSecretPasteUnprompted() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted: [(UUID, Bool)] = []
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, onPaste: { pasted.append(($0, $1)) })
        let id = try await insertTextItem("ordinary", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: true)

        // No pasteGateTask should have been spawned; onPaste fired synchronously.
        XCTAssertNil(vm.pasteGateTask, "a non-secret paste spawns no gate task")
        XCTAssertEqual(pasted.count, 1, "a non-secret row pastes synchronously, exactly as today")
        XCTAssertEqual(pasted.first?.1, true, "the asPlainText mode is passed through")
        XCTAssertTrue(gate.reasons.isEmpty, "no prompt for a non-secret row")
    }

    // 24. With the credential gate OFF, a credential pastes unprompted.
    func testGateOffPastesCredentialUnprompted() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted = false
        let (vm, store, _, crypto, _, _) = try makeVM(
            gate: gate,
            settings: credentialSettings(requireForCredentials: false),
            onPaste: { _, _ in pasted = true }
        )
        let id = try await insertCredentialItem("ghp_gateoffpaste0000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)

        XCTAssertNil(vm.pasteGateTask, "gate off: no gate task")
        XCTAssertTrue(pasted, "gate off: a credential pastes directly")
        XCTAssertTrue(gate.reasons.isEmpty, "gate off: no prompt")
    }

    // 25. A row revealed THIS session pastes without a second prompt (the seconds-old grant covers it).
    func testRevealedCredentialPastesWithoutSecondPrompt() async throws {
        let gate = FakeAuthGate(result: true)
        var pasted = false
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, onPaste: { _, _ in pasted = true })
        let id = try await insertCredentialItem("ghp_revealthenpaste000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertEqual(gate.reasons.count, 1, "precondition: revealing prompted once")

        vm.pasteRow(id: id, asPlainText: false)

        XCTAssertNil(vm.pasteGateTask, "a revealed row needs no paste-gate task")
        XCTAssertTrue(pasted, "the revealed grant lets the paste fire")
        XCTAssertEqual(gate.reasons.count, 1, "still one prompt total: the reveal covers the paste")
    }

    // MARK: - isAuthenticating (fix-09 #3: keep the panel open during auth)

    // 30. isAuthenticating is true while the reveal's auth prompt is in flight and resets once
    // it resolves, on the SUCCESS path. `PanelWindow.suppressAutoHide` reads this flag in
    // production so the auth sheet taking key doesn't read as a click-away.
    func testIsAuthenticatingDuringRevealTogglesAndResetsOnSuccess() async throws {
        let gate = BlockingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let token = "ghp_isauthenticating00000000000000000000"
        let id = try await insertCredentialItem(token, into: store, crypto: crypto)
        await vm.reload()
        XCTAssertFalse(vm.isAuthenticating, "precondition: not authenticating before the reveal")

        vm.toggleReveal(rowID: id)
        while !gate.isWaiting { await Task.yield() }
        XCTAssertTrue(vm.isAuthenticating, "isAuthenticating is true while the auth sheet is up")

        gate.release()
        await vm.revealTask?.value

        XCTAssertFalse(vm.isAuthenticating, "isAuthenticating resets once the auth completes")
        XCTAssertEqual(vm.revealedContent[id], token, "the reveal itself still succeeds")
    }

    // 31. The FAILURE path resets isAuthenticating too (the defer, not just the happy path),
    // and a cancelled/failed reveal stores nothing.
    func testIsAuthenticatingResetsOnFailedReveal() async throws {
        let gate = BlockingAuthGate(result: false)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_isauthfails000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        while !gate.isWaiting { await Task.yield() }
        XCTAssertTrue(vm.isAuthenticating, "authenticating while the (failing) gate is in flight")

        gate.release()
        await vm.revealTask?.value

        XCTAssertFalse(vm.isAuthenticating, "isAuthenticating resets on the failure path too")
        XCTAssertNil(vm.revealedContent[id], "a failed auth stores nothing")
    }

    // 32. The gated paste (deliverGated) shares the SAME flag: one seam wraps every
    // authGate.authenticate call, so a secret paste's prompt also keeps the panel open.
    func testIsAuthenticatingDuringGatedPasteTogglesAndResets() async throws {
        let gate = BlockingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_isauthpaste00000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)
        while !gate.isWaiting { await Task.yield() }
        XCTAssertTrue(vm.isAuthenticating, "the paste gate's prompt sets isAuthenticating too")

        gate.release()
        await vm.pasteGateTask?.value

        XCTAssertFalse(vm.isAuthenticating, "isAuthenticating resets once the gated paste's auth completes")
    }

    // 33. requestUnlock's prompt shares the same flag as well.
    func testIsAuthenticatingDuringUnlockTogglesAndResets() async throws {
        let gate = BlockingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        try await insertTextItem("row", into: store, crypto: crypto)
        vm.setLocked(true)

        vm.requestUnlock()
        let task = vm.unlockTask
        while !gate.isWaiting { await Task.yield() }
        XCTAssertTrue(vm.isAuthenticating, "unlock's prompt sets isAuthenticating too")

        gate.release()
        await task?.value

        XCTAssertFalse(vm.isAuthenticating, "isAuthenticating resets once unlock's auth completes")
    }

    // 34. fix-09 #3 invariant: an EXPLICIT hide (Esc / hotkey -> panelDidHide) while a reveal's
    // auth sheet is still up must STILL wipe. suppressAutoHide only vetoes the resignKey
    // click-away; it must never let panelDidHide skip the re-mask. The reveal whose auth resolves
    // AFTER the hide stores nothing (panelDidHide's revealTask.cancel), and the flag still resets.
    func testPanelDidHideMidAuthWipesAndLateRevealStoresNothing() async throws {
        let gate = BlockingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_midauthhide000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        while !gate.isWaiting { await Task.yield() }
        XCTAssertTrue(vm.isAuthenticating, "precondition: the auth sheet is in flight")

        vm.panelDidHide()                 // explicit dismiss mid-auth (not the suppressed resignKey)
        gate.release()                    // auth resolves true only AFTER the hide
        await vm.revealTask?.value

        XCTAssertNil(vm.revealedContent[id], "an explicit hide mid-auth wipes; the late success stores nothing")
        XCTAssertTrue(vm.revealedContent.isEmpty, "no revealed plaintext survives the hide")
        XCTAssertFalse(vm.isAuthenticating, "isAuthenticating resets once the gate resolves, even after a hide")
    }

    // 35. Same wipe invariant when a lock lands mid-auth (idle auto-lock / ⌥⌘V): setLocked cancels
    // the reveal task AND flips isLocked, so the late-succeeding reveal is blocked by both guards
    // and the flag resets. fix-09 keeps the panel open during auth, so this race is now reachable.
    func testSetLockedMidAuthRevealStoresNothing() async throws {
        let gate = BlockingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_midauthlock000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        while !gate.isWaiting { await Task.yield() }

        vm.setLocked(true)                // lock while the auth sheet is up
        gate.release()
        await vm.revealTask?.value

        XCTAssertTrue(vm.isLocked, "the lock holds")
        XCTAssertNil(vm.revealedContent[id], "a lock mid-auth wipes; the late success stores nothing")
        XCTAssertFalse(vm.isAuthenticating, "isAuthenticating resets once the gate resolves")
    }

    // 36. A nil gate reveal fails closed WITHOUT ever touching isAuthenticating: no gate means no
    // prompt is shown, so there is nothing to keep the panel open for (the authenticate seam guards
    // the flag behind the gate). No crash, nothing revealed.
    func testRevealWithNilGateFailsClosedAndLeavesFlagUntouched() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: nil)
        let id = try await insertCredentialItem("ghp_nilgatereveal00000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value

        XCTAssertNil(vm.revealedContent[id], "a nil gate fails closed: nothing revealed")
        XCTAssertFalse(vm.isAuthenticating, "a nil gate never sets isAuthenticating (no prompt to keep open for)")
    }

    // 37. fix-09 should-fix: revealTask and pasteGateTask are separate slots, so a reveal's
    // auth sheet and a DIFFERENT row's gated-paste auth sheet can be up at the same time. A
    // plain boolean would let the first call's `defer` clear the flag while the second's
    // sheet is still showing, losing the resignKey auto-hide veto mid-auth; the depth
    // counter must keep the flag true until BOTH resolve, and only then drop it.
    func testOverlappingAuthsKeepFlagUntilBothResolve() async throws {
        let gate = QueueingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let revealID = try await insertCredentialItem("ghp_overlapreveal000000000000000000000", into: store, crypto: crypto)
        let pasteID = try await insertCredentialItem("ghp_overlappaste0000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: revealID)              // slot 1: revealTask -> authenticate call 0
        while gate.waitingCount < 1 { await Task.yield() }

        vm.pasteRow(id: pasteID, asPlainText: false)  // slot 2: pasteGateTask -> authenticate call 1
        while gate.waitingCount < 2 { await Task.yield() }
        XCTAssertTrue(vm.isAuthenticating, "precondition: two auths in flight at once")

        gate.release(0)                                // resolve the reveal's auth first
        await vm.revealTask?.value
        XCTAssertTrue(vm.isAuthenticating, "the paste's auth sheet is still up: the flag must stay true")

        gate.release(0)                                // the paste's continuation, now at index 0
        await vm.pasteGateTask?.value
        XCTAssertFalse(vm.isAuthenticating, "both auths resolved: the flag drops")
    }

    // MARK: - Idle auto-lock

    // 26. panelDidHide arms the idle lock at exactly now() + idleLockSeconds.
    func testPanelDidHideArmsIdleLockAtConfiguredDate() throws {
        let (vm, _, _, _, _, spy) = try makeVM(gate: FakeAuthGate(result: true),
                                               settings: credentialSettings(idleSeconds: 300))
        vm.panelDidHide()

        XCTAssertEqual(spy.scheduledDates.count, 1, "one idle-lock schedule on hide")
        XCTAssertEqual(spy.scheduledDates[0].timeIntervalSince1970,
                       base.addingTimeInterval(300).timeIntervalSince1970,
                       accuracy: 0.001,
                       "armed at now() + idleLockSeconds")
    }

    // 27. idleLockSeconds == 0 (the Never tag) arms nothing.
    func testIdleLockZeroArmsNothing() throws {
        let (vm, _, _, _, _, spy) = try makeVM(gate: FakeAuthGate(result: true),
                                               settings: credentialSettings(idleSeconds: 0))
        vm.panelDidHide()

        XCTAssertTrue(spy.scheduledDates.isEmpty, "0 = Never: no idle-lock schedule")
        XCTAssertFalse(spy.hasPending)
    }

    // 28. The next open's onAppear cancels a pending idle lock (release-cancels).
    func testOnAppearCancelsPendingIdleLock() throws {
        let (vm, _, _, _, _, spy) = try makeVM(gate: FakeAuthGate(result: true),
                                               settings: credentialSettings(idleSeconds: 300))
        vm.panelDidHide()
        XCTAssertEqual(spy.scheduledDates.count, 1)
        XCTAssertTrue(spy.hasPending)

        vm.onAppear()

        XCTAssertEqual(spy.cancelCount, 1, "opening cancels the pending idle lock")
        XCTAssertFalse(spy.hasPending, "no idle timer survives an open")
    }

    // 29. Firing the armed idle lock invokes onIdleLock (the app wires it to lockNow(false)).
    func testIdleFireInvokesOnIdleLock() async throws {
        var idleFired = 0
        let (vm, _, _, _, _, spy) = try makeVM(gate: FakeAuthGate(result: true),
                                               settings: credentialSettings(idleSeconds: 300),
                                               onIdleLock: { idleFired += 1 })
        vm.panelDidHide()
        XCTAssertTrue(spy.hasPending, "precondition: an idle lock is armed")

        await spy.fire()

        XCTAssertEqual(idleFired, 1, "firing the armed idle lock invokes onIdleLock")
    }

    // MARK: - fix-10: the never-built-VM seed (buildPanelIfNeeded, root cause F2)

    // 38. Mechanism proof for Decision 2's "belt and braces" seed. `buildPanelIfNeeded` now calls
    // `vm.setLocked(requireTouchIDOnOpen || mustAuthenticateOnOpen)` immediately after
    // construction, so a VM the popover's `pasteClip` reaches for the FIRST time (panic before
    // any panel open, or Touch-ID-on-open with the panel never opened) can never be born
    // unlocked. AppDelegate itself is not constructible under `swift test` (the window-server
    // abort noted at the top of MenuBarPopoverModelTests), so this pins, at the VM level, the
    // guarantee the seed depends on: `setLocked(true)` called right after construction -- before
    // any interaction, mirroring the seed -- then `reload()` then `pasteRow`, exactly `pasteClip`'s
    // sequence, refuses delivery for a PLAIN row. A non-secret row has no auth gate of its own
    // (`deliverGated` only prompts for secret-shaped rows); only the panel-level `isLocked` guard
    // stops it, which is exactly what a freshly-built, never-seeded VM used to lack.
    func testFreshlySeededLockedVMRefusesPasteForAnyRowShape() async throws {
        var pasted = false
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), onPaste: { _, _ in pasted = true })
        let plainID = try await insertTextItem("ordinary note", into: store, crypto: crypto)

        vm.setLocked(true)      // mirrors buildPanelIfNeeded's seed, either auth setting on
        await vm.reload()       // mirrors pasteClip's reload-before-paste

        vm.pasteRow(id: plainID, asPlainText: false)

        XCTAssertFalse(pasted, "a VM seeded locked at birth must refuse paste, even for a non-secret row")
        XCTAssertNil(vm.pasteGateTask, "locked short-circuits before any gate task is even spawned")
    }

    // 39. Belt AND braces: the seed also blocks a credential row even when this VM's OWN
    // per-credential gate (`requireTouchIDForCredentials`) is off -- the panel-level lock from the
    // seed wins regardless, so turning off the credential-specific prompt can never reopen the
    // never-built-VM hole the seed closes.
    func testFreshlySeededLockedVMRefusesPasteForCredentialRowEvenWithCredentialGateOff() async throws {
        var pasted = false
        let (vm, store, _, crypto, _, _) = try makeVM(
            gate: FakeAuthGate(result: true),
            settings: credentialSettings(requireForCredentials: false),
            onPaste: { _, _ in pasted = true }
        )
        let credID = try await insertCredentialItem("ghp_neverseeded0000000000000000000000", into: store, crypto: crypto)

        vm.setLocked(true)
        await vm.reload()

        vm.pasteRow(id: credID, asPlainText: false)

        XCTAssertFalse(pasted, "the panel-level lock from the seed wins even with the credential gate off")
    }

    // MARK: - fix-11: hide wipes content

    // 40. Hide wipes the pane's decrypted detail + the search needle, WITH the preview pane on
    // (detail follows selectedID).
    func testPanelDidHideClearsDetailAndSearchTextPaneOn() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        let id = try await insertTextItem("pane detail body", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        await vm.detailTask?.value
        vm.searchText = "needle"
        XCTAssertNotNil(vm.detail, "precondition: the pane loaded a detail")

        vm.panelDidHide()

        XCTAssertNil(vm.detail, "hide wipes the pane's decrypted detail")
        XCTAssertNil(vm.peekedID)
        XCTAssertEqual(vm.searchText, "", "hide drops the search needle (it may itself be a secret being typed)")
    }

    // 41. Hide wipes the peeked detail and closes the peek, WITH the preview pane off (the
    // pane-off Space surface).
    func testPanelDidHideClearsDetailAndPeekPaneOff() async throws {
        var paneOff = AppSettings.default
        paneOff.previewPaneEnabled = false
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOff)
        let id = try await insertTextItem("peeked body", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        vm.togglePeek()
        await vm.detailTask?.value
        XCTAssertNotNil(vm.detail, "precondition: the peek loaded a detail")
        XCTAssertEqual(vm.peekedID, id)

        vm.panelDidHide()

        XCTAssertNil(vm.detail, "hide wipes the peeked detail")
        XCTAssertNil(vm.peekedID, "hide closes the peek")
    }

    // 42. Hide cancels an in-flight detail load -- closes the hide-mid-load hole: a hide can no
    // longer let a late detailTask land plaintext into a hidden panel. Mirrors test 2
    // (`testLockCancelsInFlightDetailLoad`) via `panelDidHide` instead of `setLocked(true)`.
    func testPanelDidHideCancelsInFlightDetailLoad() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        let id = try await insertTextItem("detail body", into: store, crypto: crypto)
        await vm.reload()

        vm.select(id)                 // starts a detail load
        let task = vm.detailTask
        vm.panelDidHide()             // cancels it before it can publish
        await task?.value

        XCTAssertNil(vm.detail, "a late detail result cannot repopulate a wiped field after hide")
    }

    // 43. Hide clears the decoded-thumbnail cache: decoded image plaintext keyed by row id
    // must not survive a hide indefinitely (idleLockSeconds can be 0 = Never).
    func testPanelDidHideClearsThumbnailCache() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true))
        let id = try await insertImageItem(into: store, crypto: crypto, bytes: Self.realPNGBytes())
        await vm.reload()
        let row = try XCTUnwrap(vm.rows.first(where: { $0.id == id }))
        let thumb = await vm.thumbnail(for: row)
        XCTAssertNotNil(thumb, "precondition: the image decoded and was cached")
        XCTAssertNotNil(vm.cachedThumbnail(for: id), "precondition: the thumbnail is in the cache")

        vm.panelDidHide()

        XCTAssertNil(vm.cachedThumbnail(for: id), "hide clears the decoded thumbnail cache")
    }

    // 44. fix-11 D5: hide deliberately KEEPS rows/allRows/searchMatchedRows -- mask-gated
    // preview strings, the same exposure class the popover model carries. Clearing them on
    // every hide (hide fires on every paste) would blank the list on every reopen for no secret
    // gained; lock is the structural wipe, the idle auto-lock is the backstop.
    func testPanelDidHideKeepsRows() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true))
        try await insertTextItem("stays visible", into: store, crypto: crypto)
        try await insertCredentialItem("ghp_staysmaskedbutlisted00000000000000000", into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(vm.rows.count, 2, "precondition: rows populated")

        vm.panelDidHide()

        XCTAssertEqual(vm.rows.count, 2, "hide keeps rows -- mask-gated previews, not raw plaintext")
        XCTAssertEqual(vm.count(for: .all), 2, "hide keeps searchMatchedRows too")
        XCTAssertNotNil(vm.newestRowID, "hide keeps allRows (newestRowID still resolves)")
    }

    // 45. fix-11 D7: a false->true flip of isMaskedForRecording clears any already-revealed
    // plaintext AND cancels an in-flight reveal, so a reveal resolving DURING a recording
    // cannot land fresh plaintext into the slot after the flag flipped.
    func testRecordingStartClearsRevealedContentAndCancelsInFlightReveal() async throws {
        let gate = BlockingAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let already = try await insertCredentialItem("ghp_alreadyrevealed00000000000000000000", into: store, crypto: crypto)
        let inFlight = try await insertCredentialItem("ghp_inflightreveal000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: already)
        while !gate.isWaiting { await Task.yield() }
        gate.release()
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[already], "precondition: a secret is currently revealed")

        vm.toggleReveal(rowID: inFlight)         // a SECOND reveal, parked mid-auth
        while !gate.isWaiting { await Task.yield() }
        let parkedReveal = vm.revealTask

        vm.isMaskedForRecording = true           // the false->true flip: the recording-start gap (D7)

        XCTAssertTrue(vm.revealedContent.isEmpty, "recording start clears the already-revealed plaintext")

        gate.release()
        await parkedReveal?.value

        XCTAssertTrue(vm.revealedContent.isEmpty,
                     "the in-flight reveal, cancelled by the recording flip, must not store fresh plaintext")
    }

    // 46. fix-11 D7 (residual gap the didSet does NOT cover): a reveal STARTED while recording is
    // ALREADY active must store nothing. The didSet only clears on the false->true FLIP; it never
    // fires for a reveal begun after recording started, and the eye / ⌘R stay live during a
    // recording (HistoryPanelView gates them on `!isLocked`, not on the recording flag). Without a
    // guard on the reveal path the plaintext lands in the slot, sits masked on-air, then RE-APPEARS
    // on screen the instant recording ends (the didSet does not fire on true->false) -- a secret
    // shown with no fresh consent, contradicting D7's "recording end changes nothing; the user
    // re-reveals with fresh consent".
    func testRevealWhileRecordingActiveStoresNothing() async throws {
        let gate = FakeAuthGate(result: true)
        let token = "ghp_revealduringrecording000000000000000"
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem(token, into: store, crypto: crypto)
        await vm.reload()

        vm.isMaskedForRecording = true            // recording already active before the reveal starts
        vm.toggleReveal(rowID: id)                // the eye / ⌘R are still live during a recording
        await vm.revealTask?.value

        XCTAssertTrue(vm.revealedContent.isEmpty,
                     "a reveal resolving while recording is active must not store plaintext into the slot")
        XCTAssertNil(vm.revealedContent[id])
    }

    // 47. The didSet is one-directional: a true->false flip (recording ends) is a structural no-op
    // (the `guard isMaskedForRecording` fails), so it neither re-fetches nor resurrects a slot the
    // start-of-recording flip cleared. A repeated true->true is likewise a no-op (`guard !oldValue`).
    func testRecordingEndDoesNotResurrectRevealedContent() async throws {
        let gate = FakeAuthGate(result: true)
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate)
        let id = try await insertCredentialItem("ghp_clearedthenrecordingends00000000000", into: store, crypto: crypto)
        await vm.reload()
        vm.toggleReveal(rowID: id)
        await vm.revealTask?.value
        XCTAssertNotNil(vm.revealedContent[id], "precondition: a secret is revealed")

        vm.isMaskedForRecording = true            // false->true: clears the slot (test 45)
        XCTAssertTrue(vm.revealedContent.isEmpty, "precondition: recording start cleared the slot")
        vm.isMaskedForRecording = true            // true->true: structural no-op, nothing changes
        vm.isMaskedForRecording = false           // true->false: must NOT resurrect the cleared slot

        XCTAssertTrue(vm.revealedContent.isEmpty, "recording end resurrects no plaintext (the user re-reveals)")
    }

    // 48. fix-11 D4: the decoded-thumbnail cache clear lives in the SHARED wipeTransientContent, so
    // LOCK clears it too, not just hide (test 43). The lock-completeness test 1 seeds no image, so
    // this pins the thumbnail leg of the lock superset explicitly.
    func testSetLockedClearsThumbnailCache() async throws {
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true))
        let id = try await insertImageItem(into: store, crypto: crypto, bytes: Self.realPNGBytes())
        await vm.reload()
        let row = try XCTUnwrap(vm.rows.first(where: { $0.id == id }))
        _ = await vm.thumbnail(for: row)
        XCTAssertNotNil(vm.cachedThumbnail(for: id), "precondition: the thumbnail is cached")

        vm.setLocked(true)

        XCTAssertNil(vm.cachedThumbnail(for: id), "lock clears the decoded thumbnail cache via the shared helper")
    }

    // 49. Lock-then-hide ordering: `panelDidHide` on an already-locked panel keeps everything wiped
    // and arms NO idle lock (the `!isLocked` guard on the idle arming). Pins that the fix-11
    // restructure of panelDidHide preserved the never-arm-when-locked rule.
    func testPanelDidHideOnLockedPanelArmsNoIdleLock() async throws {
        let (vm, store, _, crypto, _, spy) = try makeVM(gate: FakeAuthGate(result: true),
                                                        settings: credentialSettings(idleSeconds: 300))
        try await insertTextItem("row", into: store, crypto: crypto)
        await vm.reload()
        vm.setLocked(true)
        XCTAssertTrue(vm.rows.isEmpty, "precondition: lock wiped the rows")

        vm.panelDidHide()

        XCTAssertTrue(spy.scheduledDates.isEmpty, "a hide on an already-locked panel arms no idle lock")
        XCTAssertTrue(vm.rows.isEmpty, "and leaves the locked panel wiped")
    }

    // 50. fix-11 D4: wipeTransientContent cancels pasteGateTask too, so a gated paste whose auth
    // sheet is still up when the panel hides must NOT fire onPaste when the gate later resolves.
    // The pasteGate leg of the five-task cancel set (mirror of test 34's revealTask, test 42's
    // detailTask), all now funneling through the one shared helper.
    func testPanelDidHideCancelsInFlightGatedPaste() async throws {
        let gate = BlockingAuthGate(result: true)
        var pasted = false
        let (vm, store, _, crypto, _, _) = try makeVM(gate: gate, onPaste: { _, _ in pasted = true })
        let id = try await insertCredentialItem("ghp_hidecancelspaste00000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.pasteRow(id: id, asPlainText: false)
        while !gate.isWaiting { await Task.yield() }
        let task = vm.pasteGateTask

        vm.panelDidHide()                 // cancels pasteGateTask via wipeTransientContent
        gate.release()                    // auth resolves true only AFTER the hide
        await task?.value

        XCTAssertFalse(pasted, "a hide mid-auth cancels the gated paste; the late success must not fire onPaste")
    }

    // 51. wipeTransientContent is idempotent: a second hide with nothing left to wipe is a safe
    // no-op (the holders are already nil/empty), so repeated hides never crash or resurrect content.
    func testPanelDidHideIsIdempotent() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        let id = try await insertTextItem("body", into: store, crypto: crypto)
        await vm.reload()
        vm.select(id)
        await vm.detailTask?.value
        vm.searchText = "needle"
        XCTAssertNotNil(vm.detail, "precondition: a detail loaded")

        vm.panelDidHide()
        vm.panelDidHide()                 // second hide: nothing to wipe, must stay clean

        XCTAssertNil(vm.detail)
        XCTAssertNil(vm.peekedID)
        XCTAssertEqual(vm.searchText, "")
        XCTAssertTrue(vm.revealedContent.isEmpty)
    }

    // MARK: - fix-11 security review (BLOCKER + MAJOR): post-hide decrypt races

    // 52. FINDING 1 (BLOCKER): wipeTransientContent sets searchText = "" as part of the hide wipe,
    // which re-arms the debounced $searchText Combine sink. When that sink eventually fires (here
    // simulated via `refilter`, the documented 120ms-debounce-bypass test seam -- see its doc
    // comment), the nil-selection fallback in `apply` picks the newest row, and the resulting
    // `selectedID` didSet used to decrypt a fresh detail straight into the now-HIDDEN panel.
    // `isPanelHidden` must block both decrypt entry points until the next real open.
    func testDebouncedRefilterAfterHideDoesNotDecryptIntoHiddenPanel() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        try await insertTextItem("newest row body", into: store, crypto: crypto)
        await vm.reload()
        await vm.detailTask?.value
        XCTAssertNotNil(vm.selectedID, "precondition: pane-on reload selected a row")
        XCTAssertNotNil(vm.detail, "precondition: the pane loaded that row's detail")

        // A needle matching nothing empties rows AND the selection via apply()'s nil-fallback.
        vm.refilter(searchText: "no-such-needle-xyz", filter: .all)
        await vm.searchTask?.value
        XCTAssertNil(vm.selectedID, "precondition: the dead-end search cleared the selection")
        XCTAssertNil(vm.detail, "precondition: nothing is selected, so nothing is shown")

        vm.panelDidHide()          // wipeTransientContent sets searchText = "", re-arming the debounce
        XCTAssertTrue(vm.isPanelHidden, "precondition: the panel is now hidden")

        // Simulate the debounced sink finally firing with the emptied needle (production would
        // deliver this ~120ms later via the Combine pipeline; refilter is the documented bypass).
        vm.refilter(searchText: "", filter: vm.activeFilter)
        let task = vm.detailTask
        await task?.value

        XCTAssertNil(vm.detail, "a post-hide debounce cascade must never decrypt into the hidden panel")
    }

    // 53. FINDING 4 (functional regression from the finding-1 fix's naive form): a plain
    // hide -> reopen must RE-DERIVE the pane's detail, not leave it permanently blank.
    // wipeTransientContent cancelled detailTask but never nilled it; reloadClearedOpenDetail
    // guards on `detailTask == nil`, so it silently refused to reload on every reopen. Verifies
    // the finding-1/finding-4 interaction: isPanelHidden (cleared by requestOpen, BEFORE the
    // reload) does not itself block this legitimate re-derive.
    func testPanelDidHideThenReopenRederivesDetailForPaneOnUser() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        let id = try await insertTextItem("body that must come back", into: store, crypto: crypto)
        await vm.reload()
        await vm.detailTask?.value
        XCTAssertNotNil(vm.detail, "precondition: the pane loaded a detail")

        vm.panelDidHide()
        XCTAssertNil(vm.detail, "precondition: hide wiped the detail")

        // Simulate reopen deterministically: requestOpen (clears isPanelHidden) then the reload
        // onAppear's `Task { await reload() }` performs -- awaited directly here instead of
        // through the untracked Task onAppear spawns, mirroring how testReloadWhileLockedStaysEmpty
        // treats a direct reload() as onAppear's guarded reload path (fix-03: awaitable, no sleeps).
        vm.requestOpen()
        XCTAssertFalse(vm.isPanelHidden, "precondition: requestOpen cleared the hidden flag")
        await vm.reload()
        await vm.detailTask?.value

        XCTAssertNotNil(vm.detail, "a plain hide -> reopen must re-derive the pane detail, not leave it blank")
        XCTAssertEqual(vm.detail?.id, id)
    }

    // MARK: - fix-11 Fable re-review MINOR: a never-opened VM must not decrypt on reload()

    // 57. AppDelegate.pasteClip headless-builds the panel VM (buildPanelIfNeeded, which now
    // calls markNeverOpened() right after construction) and calls reload() for a popover
    // one-tap paste WITHOUT ever calling requestOpen()/onAppear() -- the panel is never shown.
    // Pre-fix (no markNeverOpened() seam at all), `isPanelHidden` defaulted false for a fresh
    // VM, so `apply`'s nil-selection fallback on this first `reload()` picked the newest row and
    // its `selectedID` didSet decrypted that row's detail straight into a VM nothing ever
    // displays -- reproduced below by simply omitting the markNeverOpened() call a caller would
    // otherwise make. markNeverOpened() itself (called here exactly as buildPanelIfNeeded calls
    // it) is the fix: a freshly built, never-opened VM must behave like a hidden one, and
    // reload() must NOT populate `detail`.
    func testFreshlyBuiltVMDoesNotDecryptDetailOnReloadWithoutAnOpen() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        try await insertTextItem("newest row body", into: store, crypto: crypto)
        vm.markNeverOpened()   // exactly what AppDelegate.buildPanelIfNeeded does post-construction

        await vm.reload()
        await vm.detailTask?.value

        XCTAssertNotNil(vm.selectedID, "precondition: apply's nil-selection fallback still picks the newest row")
        XCTAssertNil(vm.detail, "a never-opened VM must not decrypt a detail nothing ever shows")
    }

    // 58. Companion: the SAME reload(), after a real open via requestOpen() (the deterministic
    // reopen pattern test 53 above documents), DOES populate detail -- proving requestOpen()
    // clears exactly the flag markNeverOpened() sets, so the fix blocks only the never-opened
    // case, not the legitimate build-then-open-then-reload path (buildPanelIfNeeded always calls
    // markNeverOpened(); openPanel always calls requestOpen()/onAppear() before any real show).
    func testOpenedVMDoesDecryptDetailOnReload() async throws {
        var paneOn = AppSettings.default
        paneOn.previewPaneEnabled = true
        let (vm, store, _, crypto, _, _) = try makeVM(gate: FakeAuthGate(result: true), settings: paneOn)
        let id = try await insertTextItem("newest row body", into: store, crypto: crypto)
        vm.markNeverOpened()   // buildPanelIfNeeded's post-construction seed

        vm.requestOpen()       // openPanel's real-open entry point clears it again
        await vm.reload()
        await vm.detailTask?.value

        XCTAssertEqual(vm.selectedID, id, "precondition: apply's nil-selection fallback picked the only row")
        XCTAssertNotNil(vm.detail, "a real open must still decrypt the pane's detail")
        XCTAssertEqual(vm.detail?.id, id)
    }

    // 54-56. FINDING 2 (MAJOR): the reveal's plaintext store must re-check isCancelled/isLocked/
    // isMaskedForRecording IMMEDIATELY before the store, not just before the decrypt await. The
    // pre-fix guard only checked those three facts BEFORE suspending in the decrypt; a state
    // change landing while parked there resumed straight into an unconditional store. Gate OFF
    // (requireTouchIDForCredentials = false) so the decrypt call is revealTask's ONLY suspension
    // point, giving a clean single place to park.

    private func revealRaceSettings() -> AppSettings {
        var s = AppSettings.default
        s.requireTouchIDForCredentials = false
        return s
    }

    func testToggleRevealDoesNotStoreWhenRecordingStartsDuringDecrypt() async throws {
        let bypass = BlockingRevealBypass(result: "ghp_racedbyrecording0000000000000000000")
        let (vm, store, _, crypto, _, _) = try makeVM(
            gate: nil, settings: revealRaceSettings(), revealBypass: bypass
        )
        let id = try await insertCredentialItem("ghp_placeholder0000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        while !bypass.isWaiting { await Task.yield() }

        vm.isMaskedForRecording = true     // flips mid-decrypt, after the pre-await guard passed
        bypass.release()
        await vm.revealTask?.value

        XCTAssertTrue(vm.revealedContent.isEmpty,
                     "a recording flip mid-decrypt must drop the plaintext, not store it after the fact")
    }

    func testToggleRevealDoesNotStoreWhenLockedDuringDecrypt() async throws {
        let bypass = BlockingRevealBypass(result: "ghp_racedbylock000000000000000000000000")
        let (vm, store, _, crypto, _, _) = try makeVM(
            gate: nil, settings: revealRaceSettings(), revealBypass: bypass
        )
        let id = try await insertCredentialItem("ghp_placeholder0000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        while !bypass.isWaiting { await Task.yield() }

        vm.setLocked(true)                 // flips mid-decrypt
        bypass.release()
        await vm.revealTask?.value

        XCTAssertTrue(vm.revealedContent.isEmpty,
                     "a lock mid-decrypt must drop the plaintext, not store it after the fact")
    }

    func testToggleRevealDoesNotStoreWhenPanelHidesDuringDecrypt() async throws {
        let bypass = BlockingRevealBypass(result: "ghp_racedbyhide000000000000000000000000")
        let (vm, store, _, crypto, _, _) = try makeVM(
            gate: nil, settings: revealRaceSettings(), revealBypass: bypass
        )
        let id = try await insertCredentialItem("ghp_placeholder0000000000000000000000000", into: store, crypto: crypto)
        await vm.reload()

        vm.toggleReveal(rowID: id)
        while !bypass.isWaiting { await Task.yield() }

        vm.panelDidHide()                  // flips mid-decrypt (cancels revealTask, among other things)
        bypass.release()
        await vm.revealTask?.value

        XCTAssertTrue(vm.revealedContent.isEmpty,
                     "a hide mid-decrypt must drop the plaintext, not store it after the fact")
    }
}
#endif
