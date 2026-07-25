// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CryptoKit

/// The taxonomy a decrypt read is classified into (fix-21 section A), driven by the thrown
/// CryptoKit error plus the row's stored `key_id` vs the active `crypto.keyID`. Pure and UI-free,
/// the same posture as `PIITagging`/`ScreenRecordingDetector`: `CryptoBox` has no row context, so
/// classification lives here rather than growing the primitive.
public enum DecryptFailureClass: String, Sendable, Equatable {
    /// GCM auth failure AND the row's key_id differs from the active key: sealed under a
    /// different key (a foreign/restored database, or pre-fix-20 orphaning).
    case keyMismatch
    /// GCM auth failure with a MATCHING key_id: tamper or bit-rot, indistinguishable inside GCM
    /// (exactly what the AAD bought detection of).
    case authFailure
    /// Any other thrown error (nonce/tag length, or anything unexpected): a structurally invalid blob.
    case corruptPayload

    /// Classify a thrown `CryptoBox.open` error. The `rowKeyID` comparison only REFINES the class
    /// after a failure already happened; it never gates whether `open` is attempted (fix-21 A2).
    public static func classify(error: Error, rowKeyID: UUID?, activeKeyID: UUID) -> DecryptFailureClass {
        guard let cryptoKitError = error as? CryptoKitError, case .authenticationFailure = cryptoKitError else {
            return .corruptPayload
        }
        return rowKeyID != nil && rowKeyID != activeKeyID ? .keyMismatch : .authFailure
    }
}

/// One row's decrypt-failure occurrence. Metadata only: no plaintext, no ciphertext. `uti` is the
/// payload's format string, never content. `Error`-conforming so `HistoryQuery`'s internal
/// `attemptOpen` choke point can carry it as a `Result` failure value (not thrown -- it is a
/// classified outcome, not a control-flow exception).
public struct DecryptFailureEvent: Equatable, Sendable, Error {
    public let itemID: UUID
    public let failureClass: DecryptFailureClass
    public let uti: String
    public let rowKeyID: UUID?

    public init(itemID: UUID, failureClass: DecryptFailureClass, uti: String, rowKeyID: UUID?) {
        self.itemID = itemID
        self.failureClass = failureClass
        self.uti = uti
        self.rowKeyID = rowKeyID
    }
}

/// Per-session, in-memory debounce (fix-21 B1): reports a given `(itemID, failureClass)` pair, or a
/// given stale-key_id item, at most once per instance's lifetime. Not persisted -- a fresh app
/// launch (a fresh `HistoryQuery`, and so a fresh ledger) re-notifies for a still-broken row,
/// deliberately: a persisted "already complained" mute is the wrong direction for a security signal.
public struct DecryptFailureLedger: Sendable {
    private struct Pair: Hashable { let itemID: UUID; let failureClass: DecryptFailureClass }
    private var seenPairs: Set<Pair> = []
    private var seenStaleKeyIDs: Set<UUID> = []

    public init() {}

    /// Filters `events` down to the ones never seen before (by `(itemID, failureClass)`), recording
    /// them as seen. A row whose class changes is a new pair and reports once more.
    public mutating func record(_ events: [DecryptFailureEvent]) -> [DecryptFailureEvent] {
        events.filter { seenPairs.insert(Pair(itemID: $0.itemID, failureClass: $0.failureClass)).inserted }
    }

    /// The staleKeyIDMetadata anomaly's own per-item debounce (not a `DecryptFailureClass`: the
    /// decrypt SUCCEEDED, so it isn't a failure pair). Filters `ids` to the ones never seen before.
    public mutating func recordStaleKeyIDs(_ ids: Set<UUID>) -> Set<UUID> {
        Set(ids.filter { seenStaleKeyIDs.insert($0).inserted })
    }
}

/// One pass's decrypt-failure signal (fix-21 B4). Metadata only: counts, up to 5 item ids (plus the
/// total in `newRowCount`), the distinct stored key_ids seen for the mismatch class, and the
/// staleKeyIDMetadata anomaly's count. Never plaintext, ciphertext, previews, or content lengths.
public struct DecryptFailureSummary: Sendable, Equatable {
    /// Rows (not events) failing THIS pass, deduped by the ledger (never-seen-before pairs) AND by
    /// `itemID`: a single row failing two DIFFERENT classes in one pass (e.g. `pasteRequest`'s
    /// per-payload loop finds one UTI tampered and another sealed under a foreign key) is one broken
    /// row to the user, never counted twice. `perClass` below still counts every event.
    public let newRowCount: Int
    public let perClass: [DecryptFailureClass: Int]
    /// Up to 5 item ids from this pass's new events.
    public let itemIDs: [UUID]
    /// Distinct stored key_ids seen alongside the active key, for the mismatch class only.
    public let mismatchKeyIDs: [UUID]
    /// The log-only staleKeyIDMetadata anomaly: a row whose payload decrypted fine but whose
    /// stored key_id lies. Never a failure, never a notice -- log-only (fix-21 A1).
    public let staleKeyIDCount: Int
    public let activeKeyID: UUID

    public init(
        newRowCount: Int,
        perClass: [DecryptFailureClass: Int],
        itemIDs: [UUID],
        mismatchKeyIDs: [UUID],
        staleKeyIDCount: Int,
        activeKeyID: UUID
    ) {
        self.newRowCount = newRowCount
        self.perClass = perClass
        self.itemIDs = itemIDs
        self.mismatchKeyIDs = mismatchKeyIDs
        self.staleKeyIDCount = staleKeyIDCount
        self.activeKeyID = activeKeyID
    }

    /// Builds a summary from one pass's filtered (never-seen) events + stale-key_id item ids, or nil
    /// when both are empty (total silence -- B2's "if empty, total silence").
    static func build(newEvents: [DecryptFailureEvent], newStaleKeyIDs: Set<UUID>, activeKeyID: UUID) -> DecryptFailureSummary? {
        guard !newEvents.isEmpty || !newStaleKeyIDs.isEmpty else { return nil }
        var perClass: [DecryptFailureClass: Int] = [:]
        for event in newEvents { perClass[event.failureClass, default: 0] += 1 }
        let mismatchKeyIDs = Array(Set(newEvents.filter { $0.failureClass == .keyMismatch }.compactMap(\.rowKeyID)))
        return DecryptFailureSummary(
            newRowCount: Set(newEvents.map(\.itemID)).count,
            perClass: perClass,
            itemIDs: Array(newEvents.prefix(5).map(\.itemID)),
            mismatchKeyIDs: mismatchKeyIDs,
            staleKeyIDCount: newStaleKeyIDs.count,
            activeKeyID: activeKeyID
        )
    }
}
