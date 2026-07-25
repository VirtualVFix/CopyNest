// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-21 (decrypt-failure surfacing) H tests 1-4: the pure failure taxonomy + the debounce ledger,
// driven with no database. Every fixture seals literal plaintext through a REAL CryptoBox under fixed
// keys/keyIDs and corrupts specific stored bytes, so the thrown CryptoKit error is genuine (empirically
// verified this session: wrong key / tampered ciphertext / right-length garbage all throw
// CryptoKitError.authenticationFailure; a truncated nonce or a short tag throw
// CryptoKitError.incorrectParameterSize).
//
// COMPILE-FAIL RED until green (G step 1) builds Sources/CopyNestCore/Security/DecryptFailure.swift.
// The shapes these tests pin (green finalizes the exact signatures):
//
//   enum DecryptFailureClass: String, Sendable, Equatable { case keyMismatch, authFailure, corruptPayload
//       static func classify(error: Error, rowKeyID: UUID?, activeKeyID: UUID) -> DecryptFailureClass }
//   struct DecryptFailureEvent: Equatable, Sendable {           // dedup identity is (itemID, failureClass)
//       let itemID: UUID; let failureClass: DecryptFailureClass; let uti: String; let rowKeyID: UUID? }
//   struct DecryptFailureLedger: Sendable {                     // per-session, in-memory, no persistence
//       init(); mutating func record(_ events: [DecryptFailureEvent]) -> [DecryptFailureEvent] }

import XCTest
import CryptoKit
@testable import CopyNestCore

final class DecryptFailureClassifierTests: XCTestCase {
    private let aad = Data("item-id|public.utf8-plain-text".utf8)
    private let plaintext = Data("a literal fixture payload, not a secret".utf8)

    private func box(_ keyID: UUID = UUID()) -> CryptoBox {
        CryptoBox(key: SymmetricKey(size: .bits256), keyID: keyID)
    }

    /// Run `open` and return the thrown error (fails the test if it unexpectedly succeeds).
    private func openError(_ body: () throws -> Data, _ what: String,
                           file: StaticString = #filePath, line: UInt = #line) -> Error {
        do { _ = try body(); XCTFail("\(what): expected open to throw", file: file, line: line); return NSError(domain: "", code: 0) }
        catch { return error }
    }

    // MARK: - 1. auth failure + FOREIGN keyID => keyMismatch. SECURITY PIN (F5 headline: a mismatch is
    // named, not swallowed).

    func testAuthFailureWithForeignKeyIDClassifiesKeyMismatch() throws {
        let keyIDA = UUID(), keyIDB = UUID()
        let boxA = box(keyIDA), boxB = box(keyIDB)
        let sealed = try boxA.seal(plaintext, aad: aad)         // sealed under key A / keyID A

        // Opened under key B: GCM auth failure. The row still carries key_id A, foreign to the active B.
        let error = openError({ try boxB.open(sealed, aad: aad) }, "foreign-key open")
        XCTAssertEqual(DecryptFailureClass.classify(error: error, rowKeyID: keyIDA, activeKeyID: keyIDB),
                       .keyMismatch, "an auth failure whose stored key_id differs from the active key is a key mismatch")
    }

    // MARK: - 2. auth failure + MATCHING keyID => authFailure (the AAD/tamper visibility F5 bought).

    func testAuthFailureWithMatchingKeyIDClassifiesAuthFailure() throws {
        let keyID = UUID()
        let boxA = box(keyID)
        let sealed = try boxA.seal(plaintext, aad: aad)

        var badCiphertext = sealed.ciphertext
        // AES.GCM's returned Data is a slice with a non-zero startIndex; a literal `[0]` traps
        // out-of-bounds (confirmed empirically this session -- crashes the whole process, not a
        // normal assertion failure). `startIndex` flips the same first byte the comment intends.
        badCiphertext[badCiphertext.startIndex] ^= 0xFF          // flip one ciphertext byte: GCM tag no longer verifies
        let tampered = SealedPayload(ciphertext: badCiphertext, nonce: sealed.nonce, tag: sealed.tag, keyID: keyID)

        let error = openError({ try boxA.open(tampered, aad: aad) }, "tampered-ciphertext open")
        XCTAssertEqual(DecryptFailureClass.classify(error: error, rowKeyID: keyID, activeKeyID: keyID),
                       .authFailure, "tamper/bit-rot under a matching key_id is an auth failure, indistinguishable inside GCM")
    }

    // MARK: - 3. structurally invalid blob => corruptPayload (the incorrectParameterSize family).

    func testStructurallyInvalidBlobClassifiesCorruptPayload() throws {
        let keyID = UUID()
        let boxA = box(keyID)
        let sealed = try boxA.seal(plaintext, aad: aad)

        // Truncated nonce: AES.GCM.Nonce(data:) throws incorrectParameterSize before any AES work.
        let truncNonce = SealedPayload(ciphertext: sealed.ciphertext, nonce: Data(repeating: 0, count: 4),
                                       tag: sealed.tag, keyID: keyID)
        let e1 = openError({ try boxA.open(truncNonce, aad: aad) }, "truncated-nonce open")
        XCTAssertEqual(DecryptFailureClass.classify(error: e1, rowKeyID: keyID, activeKeyID: keyID),
                       .corruptPayload, "a truncated nonce is a structural corruption, not an auth failure")

        // Short tag: AES.GCM.SealedBox(nonce:ciphertext:tag:) throws incorrectParameterSize.
        let shortTag = SealedPayload(ciphertext: sealed.ciphertext, nonce: sealed.nonce,
                                     tag: Data(repeating: 0, count: 4), keyID: keyID)
        let e2 = openError({ try boxA.open(shortTag, aad: aad) }, "short-tag open")
        XCTAssertEqual(DecryptFailureClass.classify(error: e2, rowKeyID: keyID, activeKeyID: keyID),
                       .corruptPayload, "a wrong-length tag is a structural corruption")
    }

    // MARK: - 4. the ledger reports each (row, class) pair exactly once per session.

    func testLedgerReportsEachRowClassPairOnce() {
        var ledger = DecryptFailureLedger()
        let id = UUID()
        let e = DecryptFailureEvent(itemID: id, failureClass: .keyMismatch,
                                    uti: PasteboardUTI.utf8PlainText, rowKeyID: UUID())

        XCTAssertEqual(ledger.record([e]).map(\.itemID), [id], "the first sighting of a (row, class) pair is reported")
        XCTAssertTrue(ledger.record([e]).isEmpty, "the same (row, class) pair is debounced on a second pass")

        // A row whose class CHANGES (further damage) is a NEW pair and reports once more.
        let changed = DecryptFailureEvent(itemID: id, failureClass: .corruptPayload,
                                          uti: PasteboardUTI.utf8PlainText, rowKeyID: nil)
        XCTAssertEqual(ledger.record([changed]).map(\.failureClass), [.corruptPayload],
                       "a changed class for the same row is a distinct pair, reported once")
        XCTAssertTrue(ledger.record([changed]).isEmpty, "and then debounced")
    }

    // MARK: - classify() completeness: the full (error shape x key_id) matrix, incl. a NULL key_id.

    func testClassifyMatrixAcrossErrorShapesAndKeyIDs() throws {
        let keyID = UUID(), foreignKeyID = UUID()
        let boxA = box(keyID), boxB = box(foreignKeyID)
        let sealed = try boxA.seal(plaintext, aad: aad)

        // (i) a genuine GCM auth failure (opened under a different key).
        let authError = openError({ try boxB.open(sealed, aad: aad) }, "auth-failure")
        // (ii) a structural failure: a truncated nonce throws incorrectParameterSize before any AES work.
        let truncNonce = SealedPayload(ciphertext: sealed.ciphertext, nonce: Data(repeating: 0, count: 4),
                                       tag: sealed.tag, keyID: keyID)
        let structError = openError({ try boxA.open(truncNonce, aad: aad) }, "structural")
        // (iii) an unexpected, non-CryptoKit error (defensive @unknown arm).
        let unknownError = NSError(domain: "test.decrypt", code: 7)

        // The decided answer for a NULL/legacy key_id column on a GCM auth failure: `.authFailure`, NOT
        // `.keyMismatch` -- a nil row key_id is treated as "matching", never over-claiming a mismatch we
        // cannot prove. Only a key_id that is present AND differs refines to `.keyMismatch`.
        XCTAssertEqual(DecryptFailureClass.classify(error: authError, rowKeyID: nil, activeKeyID: keyID),
                       .authFailure, "a NULL key_id auth failure is an auth failure, never a claimed mismatch")
        XCTAssertEqual(DecryptFailureClass.classify(error: authError, rowKeyID: keyID, activeKeyID: keyID),
                       .authFailure, "a matching key_id auth failure is tamper/bit-rot")
        XCTAssertEqual(DecryptFailureClass.classify(error: authError, rowKeyID: foreignKeyID, activeKeyID: keyID),
                       .keyMismatch, "a present, foreign key_id auth failure is a key mismatch")

        // A non-auth error is always `.corruptPayload`; the key_id refinement applies ONLY to a GCM auth
        // failure, so nil / matching / foreign all land the same for a structural or unexpected error.
        for rowKeyID in [nil, keyID, foreignKeyID] as [UUID?] {
            XCTAssertEqual(DecryptFailureClass.classify(error: structError, rowKeyID: rowKeyID, activeKeyID: keyID),
                           .corruptPayload, "a structural error is corrupt regardless of key_id")
            XCTAssertEqual(DecryptFailureClass.classify(error: unknownError, rowKeyID: rowKeyID, activeKeyID: keyID),
                           .corruptPayload, "an unexpected non-CryptoKit error is corrupt regardless of key_id")
        }
    }

    // MARK: - ledger edge: two DIFFERENT classes for the SAME row debounce independently.

    func testLedgerDebouncesDistinctClassesForSameRowIndependently() {
        var ledger = DecryptFailureLedger()
        let id = UUID()
        let mismatch = DecryptFailureEvent(itemID: id, failureClass: .keyMismatch,
                                           uti: PasteboardUTI.utf8PlainText, rowKeyID: UUID())
        let corrupt = DecryptFailureEvent(itemID: id, failureClass: .corruptPayload,
                                          uti: PasteboardUTI.utf8PlainText, rowKeyID: nil)

        let filtered = ledger.record([mismatch, corrupt])
        XCTAssertEqual(Set(filtered.map(\.failureClass)), [.keyMismatch, .corruptPayload],
                       "two DIFFERENT classes for one row are distinct pairs: both report in the same pass")
        XCTAssertTrue(ledger.record([mismatch, corrupt]).isEmpty, "and both are debounced on a later pass")
    }

    // MARK: - Fable review FIX F(2): newRowCount is deduped by ITEM, not by raw event count. A single
    // row that fails two DIFFERENT classes in the same pass (e.g. one payload UTI tampered, another
    // sealed under a foreign key -- `pasteRequest`'s per-payload loop can produce exactly this) is one
    // broken row to the user, not two; the user-facing count must not double-count it.

    func testNewRowCountDedupesByItemIDNotRawEventCount() throws {
        let id = UUID(), activeKeyID = UUID()
        let mismatch = DecryptFailureEvent(itemID: id, failureClass: .keyMismatch,
                                           uti: PasteboardUTI.utf8PlainText, rowKeyID: UUID())
        let corrupt = DecryptFailureEvent(itemID: id, failureClass: .corruptPayload,
                                          uti: PasteboardUTI.rtf, rowKeyID: nil)

        let summary = try XCTUnwrap(DecryptFailureSummary.build(
            newEvents: [mismatch, corrupt], newStaleKeyIDs: [], activeKeyID: activeKeyID))
        XCTAssertEqual(summary.newRowCount, 1, "one row failing two classes in one pass reads as ONE broken row")
        XCTAssertEqual(summary.perClass[.keyMismatch], 1, "per-class counts still reflect every event")
        XCTAssertEqual(summary.perClass[.corruptPayload], 1)
    }

    // MARK: - summary build: an anomaly-only pass carries newRowCount 0 (the app's `> 0` notice gate
    // drops it), and a fully-empty pass is total silence (nil).

    func testAnomalyOnlySummaryHasZeroNewRowCountAndEmptyPassIsNil() throws {
        let activeKeyID = UUID(), staleID = UUID()

        let anomaly = try XCTUnwrap(
            DecryptFailureSummary.build(newEvents: [], newStaleKeyIDs: [staleID], activeKeyID: activeKeyID),
            "a stale-key_id anomaly still produces a summary (the log-only channel)")
        XCTAssertEqual(anomaly.newRowCount, 0, "a lying-but-decryptable row is not a failure: newRowCount stays 0")
        XCTAssertTrue(anomaly.perClass.isEmpty, "no failure classes for an anomaly-only pass")
        XCTAssertEqual(anomaly.staleKeyIDCount, 1)

        XCTAssertNil(DecryptFailureSummary.build(newEvents: [], newStaleKeyIDs: [], activeKeyID: activeKeyID),
                     "nothing new at all is total silence: no summary, so no notice and no log line")
    }
}
