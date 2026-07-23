// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// fix-26: the self-healing launch sweep for the partial->hideAll fragment purge. feature-17 R4
/// runs that purge once, inside a fire-and-forget Task in AppDelegate; if it throws (purgeFailed,
/// nothing retries) or the app quits before the Task lands, plaintext mask_head/mask_tail
/// fragments sit at rest under hide-all forever, because every later settings write compares
/// old == new style and purgesStoredFragments never fires again. `reconcileStoredFragmentsAtLaunch`
/// is the pure orchestration AppDelegate runs on bootstrap once the store opens: if the active
/// style is `.hideAll`, clear any leftover fragments; idempotent, cheap no-op UPDATE otherwise.
///
/// These tests pin the fix-26 contract against a REAL ClipStore where the sweep must actually
/// clear disk state (contracts 2, 5) and against the pure seam with spy closures where only the
/// orchestration matters (contracts 3, 4). All fragment values here are obviously-fake.
final class SecretMaskLaunchReconcileTests: ClipStoreTestCase {
    /// Inserts a secret-shaped row carrying stored fragments, the exact at-rest state a failed or
    /// skipped partial->hideAll purge leaves behind. Fragments are obviously-fake.
    @discardableResult
    private func insertSecret(
        into store: ClipStore,
        crypto: CryptoBox,
        _ text: String,
        maskHead: String?,
        maskTail: String?
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .credential,
            byteSize: bytes.count,
            contentHash: Self.randomHash(),
            encryption: EncryptionMetadata(keyID: crypto.keyID),
            charCount: text.count,
            maskHead: maskHead,
            maskTail: maskTail
        )
        try await store.insert(item)
        return item.id
    }

    // MARK: - Contract 2: the sweep clears fragments a failed/skipped purge left behind

    // A hide-all user boots with fragments still at rest (a prior partial->hideAll purge threw, or
    // the app quit before its fire-and-forget Task ran). The launch reconcile must clear them all,
    // regardless of the past purge outcome, so the at-rest guarantee self-heals.
    func testReconcileClearsFragmentsAFailedPurgeLeftBehindWhenStyleIsHideAll() async throws {
        let store = self.store!   // local binding: an implicit self capture in the @Sendable closure below
        let a = try await insertSecret(into: store, crypto: crypto, "aaaabbbbccccdddd", maskHead: "aaaa", maskTail: "dddd")
        let b = try await insertSecret(into: store, crypto: crypto, "eeeeffffgggghhhh", maskHead: "eeee", maskTail: "hhhh")

        let outcome = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll,
            clearStoredFragments: { try await store.clearMaskFragments() }
        )

        XCTAssertEqual(outcome, .swept(changed: true), "a hide-all launch with leftover fragments sweeps and reports rows changed")
        let rowA = try await rawMaskColumns(for: a)
        let rowB = try await rawMaskColumns(for: b)
        XCTAssertNil(rowA.head); XCTAssertNil(rowA.tail)
        XCTAssertNil(rowB.head); XCTAssertNil(rowB.tail)
    }

    // Store-level idempotency at the reconcile boundary: a second boot (nothing left to clear) is a
    // no-op that reports no change, the signal the log split (contract 4) keys on.
    func testReconcileOnAnAlreadyCleanHideAllStoreIsANoOp() async throws {
        let store = self.store!   // local binding: an implicit self capture in the @Sendable closures below
        try await insertSecret(into: store, crypto: crypto, "aaaabbbbccccdddd", maskHead: "aaaa", maskTail: "dddd")
        _ = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll, clearStoredFragments: { try await store.clearMaskFragments() })

        let second = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll, clearStoredFragments: { try await store.clearMaskFragments() })

        XCTAssertEqual(second, .swept(changed: false), "a second hide-all boot changes nothing: the every-launch no-op stays silent")
    }

    // MARK: - Contract 3: a partial style does NOT sweep at launch

    // Under any partial style the stored fragments are still guard-legal for that style (render just
    // derives the new slice), so the launch reconcile must not fire the clear at all. Pinned by both
    // the .notApplicable outcome and a spy proving the clear closure is never invoked -- so no store
    // write touches the rows -- with the raw columns left intact.
    func testReconcileDoesNotSweepForAnyPartialStyleAndLeavesFragmentsIntact() async throws {
        let store = self.store!   // local binding: an implicit self capture in the @Sendable closure below
        for style in [SecretMaskStyle.showTail, .showHead, .showEnds] {
            let id = try await insertSecret(into: store, crypto: crypto, "aaaabbbbccccdddd", maskHead: "aaaa", maskTail: "dddd")
            let calls = ClearCallCounter()

            let outcome = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
                style: style,
                clearStoredFragments: {
                    calls.increment()
                    return try await store.clearMaskFragments()
                }
            )

            XCTAssertEqual(outcome, .notApplicable, "\(style): a partial style never sweeps at launch")
            XCTAssertEqual(calls.count, 0, "\(style): the clear closure is never invoked, so no store write runs")
            let cols = try await rawMaskColumns(for: id)
            XCTAssertEqual(cols.head, "aaaa", "\(style): the stored head survives an untriggered sweep")
            XCTAssertEqual(cols.tail, "dddd", "\(style): the stored tail survives an untriggered sweep")

            try await store.deleteAll(preservePinned: false)   // isolate each style iteration
        }
    }

    // MARK: - Contract 4: the outcome drives the changed/no-op log split

    // AppDelegate maps this outcome to a fact-only log the same way it maps applyStyleChange's
    // StyleChangePurgeOutcome: .swept(changed: true) -> ONE "Mask fragments cleared" line;
    // .swept(changed: false) -> SILENT (the every-launch no-op, so the log never fills with noise).
    // The outcome carries only a Bool, never a count, so no count can reach the log by construction.
    func testReconcileOutcomeDrivesTheLogSplitChangedVersusNoOp() async {
        let changed = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll, clearStoredFragments: { 3 })   // 3 rows actually cleared
        XCTAssertEqual(changed, .swept(changed: true), "rows changed -> the caller logs the fact-only line")

        let single = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll, clearStoredFragments: { 1 })   // exactly one row: pins the `> 0` boundary
        XCTAssertEqual(single, .swept(changed: true), "one row changed is already `changed: true`: the boundary is `> 0`, not `> 1`")

        let noop = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll, clearStoredFragments: { 0 })   // nothing stored: idempotent no-op
        XCTAssertEqual(noop, .swept(changed: false), "no rows changed -> the caller stays silent")
    }

    // A thrown sweep must report .sweepFailed, distinct from a silent no-op, so AppDelegate logs an
    // error instead of a swallowed success (the F4 lesson from the settings-time purge).
    func testReconcileReportsSweepFailureDistinctly() async {
        struct SweepError: Error {}
        let outcome = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll, clearStoredFragments: { throw SweepError() })
        XCTAssertEqual(outcome, .sweepFailed, "a thrown sweep reports .sweepFailed, distinct from .swept(changed: false)")
    }

    // MARK: - Contract 5: the sweep never reads or decrypts payloads

    // A ClipStore keyed with the WRONG CryptoBox cannot open any payload sealed by another key. If
    // the launch sweep still clears fragments through that store WITHOUT error, it proves the sweep
    // path touches only mask_head/mask_tail and never reads/decrypts a payload -- the store-level
    // analogue of capture's ContentReadRecordingPasteboard no-read proof. Belt and braces: the
    // ciphertext bytes are byte-for-byte identical afterward, so the sweep rewrites no payload.
    func testLaunchSweepNeverReadsOrDecryptsPayloads() async throws {
        let path = NSTemporaryDirectory() + "copynest-fix26-nodecrypt-\(UUID().uuidString).sqlite"
        defer { try? FileManager.default.removeItem(atPath: path) }

        let keyA = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let storeA = try ClipStore(databasePath: path, crypto: keyA)
        let id = try await insertSecret(into: storeA, crypto: keyA, "aaaabbbbccccdddd", maskHead: "aaaa", maskTail: "dddd")
        let cipherBefore = try await storeA.dbQueue.read { db in
            try Data.fetchOne(db, sql: "SELECT ciphertext FROM payloads WHERE item_id = ?", arguments: [id.uuidString])
        }
        XCTAssertNotNil(cipherBefore, "precondition: the row has a sealed ciphertext payload")

        // A second store over the SAME file with an unrelated key: it cannot decrypt storeA's rows.
        let keyB = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let storeB = try ClipStore(databasePath: path, crypto: keyB)

        let outcome = await SecretMaskPolicy.reconcileStoredFragmentsAtLaunch(
            style: .hideAll,
            clearStoredFragments: { try await storeB.clearMaskFragments() }
        )

        XCTAssertEqual(outcome, .swept(changed: true),
                       "the sweep clears through a store that CANNOT decrypt: it never attempted a decrypt")
        let cipherAfter = try await storeB.dbQueue.read { db in
            try Data.fetchOne(db, sql: "SELECT ciphertext FROM payloads WHERE item_id = ?", arguments: [id.uuidString])
        }
        XCTAssertEqual(cipherAfter, cipherBefore, "the sweep rewrites no payload: ciphertext is byte-for-byte untouched")
        // Row is deliberately not Sendable (GRDB), so extract the plain-String columns inside the
        // closure rather than returning the Row itself across the actor hop.
        let cols = try await storeB.dbQueue.read { db -> (head: String?, tail: String?) in
            let row = try Row.fetchOne(db, sql: "SELECT mask_head, mask_tail FROM items WHERE id = ?", arguments: [id.uuidString])!
            return (row["mask_head"], row["mask_tail"])
        }
        XCTAssertNil(cols.head, "the leftover head fragment is gone")
        XCTAssertNil(cols.tail, "the leftover tail fragment is gone")
    }
}

/// Thread-safe call counter for the reconcile seam's `@Sendable` clear closure: this test class
/// isn't actor-isolated, so a plain captured `var` fails the Sendable check. Mirrors the
/// lock-based CallOrderRecorder pattern used by the applyStyleChange tests.
private final class ClearCallCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var _count = 0

    func increment() {
        lock.lock(); defer { lock.unlock() }
        _count += 1
    }

    var count: Int {
        lock.lock(); defer { lock.unlock() }
        return _count
    }
}
