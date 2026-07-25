// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation
import Security
import CryptoKit

/// Master-key store that binds the key to device hardware: the 256-bit master key is ECIES-wrapped
/// under a permanent, non-extractable Secure-Enclave P-256 key and only the wrapped blob + keyID
/// persist in the Keychain (decisions 1-5). Conforms to the same `MasterKeyStoring` seam every key
/// consumer already uses, so `CryptoBox` and every caller are source-compatible.
///
/// Drives its wrapped coordinate through `KeychainItemEngine`, same as `KeychainMasterKeyStore` (fix-20
/// sections B/C/D). The raw coordinate is read through a second, non-migrating engine (`rawEngine`):
/// the composite raw -> SE-wrapped migration writes the wrapped blob directly into the data-protection
/// domain with no intermediate legacy-wrapped state (decision C6), so peeking the raw item must not
/// trigger the raw coordinate's OWN independent migrate-to-DP side effect.
///
/// Runtime fallback (decision 4): the availability probe succeeds on SE hardware even when unsigned,
/// but creating the PERMANENT key returns `-34018` (`errSecMissingEntitlement`) from any
/// non-properly-signed binary (`swift test`, `make run`). So the create/migrate arm catches that case
/// (and `errSecUnimplemented`, no SE token) and degrades to the software `KeychainMasterKeyStore`, the
/// raw-key path, unchanged. The steady-state unwrap (a committed wrapped item) never falls back: an
/// unwrap failure fails loud, never mints a new key over orphaned history.
public final class SecureEnclaveMasterKeyStore: MasterKeyStoring, @unchecked Sendable {
    private let wrap: KeyWrapping
    private let wrappedEngine: KeychainItemEngine
    private let rawEngine: KeychainItemEngine
    private let legacy: KeychainMasterKeyStore   // software-fallback store, same raw coordinates

    /// Test/factory seam, same guard posture as `KeychainMasterKeyStore.init(client:coordinates:)`
    /// (fix-20 audit MEDIUM 3): unguarded for a fake client, DEBUG-only precondition when a REAL
    /// `SystemKeychainItemClient` meets a production coordinate under XCTest.
    init(client: KeychainItemClient, wrap: KeyWrapping,
         wrappedCoordinates: ItemCoordinates, rawCoordinates: ItemCoordinates) {
        #if DEBUG
        KeychainGuard.assertNotForbidden(client: client, coordinates: wrappedCoordinates)
        KeychainGuard.assertNotForbidden(client: client, coordinates: rawCoordinates)
        #endif
        self.wrap = wrap
        self.wrappedEngine = KeychainItemEngine(client: client, coordinates: wrappedCoordinates, role: "wrapped")
        self.rawEngine = KeychainItemEngine(client: client, coordinates: rawCoordinates, role: "raw")
        self.legacy = KeychainMasterKeyStore(client: client, coordinates: rawCoordinates)
    }

    /// Production-shape convenience init (no defaulted service/account/legacy, fix-20 section E).
    public convenience init(wrap: KeyWrapping = SecureEnclaveKeyWrap(), wrappedService: String,
                            account: String, legacy: KeychainMasterKeyStore) {
        self.init(client: SystemKeychainItemClient(), wrap: wrap,
                  wrappedCoordinates: ItemCoordinates(service: wrappedService, account: account),
                  rawCoordinates: legacy.coordinates)
    }

    public static func isAvailable() -> Bool { SecureEnclaveProbe.isAvailable() }

    public func loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID) {
        let report = try loadOrCreateReporting()
        return (report.key, report.keyID)
    }

    /// fix-21 C4/F6: the truthful counterpart of `loadOrCreate()`, which now defers to this and
    /// discards the report -- reports which arm actually ran instead of letting the caller infer it
    /// from the concrete type (the old, provably wrong, inference). `onEvent` is wired on a
    /// per-call COPY of each engine (a value type), so it changes nothing about which branch runs
    /// or what it returns; `MasterKeyReportingParityTests` pins the two entry points identical.
    public func loadOrCreateReporting() throws -> MasterKeyLoadReport {
        var events: [KeyStoreEvent] = []
        var wrapped = wrappedEngine
        wrapped.onEvent = { events.append($0) }
        var raw = rawEngine
        raw.onEvent = { events.append($0) }

        // Steady state: a committed wrapped item. FAIL LOUD on any unwrap failure, never fall back to
        // the software store here, because that would find no raw item and mint a NEW key+keyID,
        // silently orphaning all SE-wrapped history. No software fallback on this branch, deliberately.
        if let (record, keyID) = try mapped({ try wrapped.resolve() }) {
            let rawKey = try wrap.unwrap(record.value)
            raw.cleanupAcrossBothDomains()
            return MasterKeyLoadReport(key: SymmetricKey(data: rawKey), keyID: keyID, provenance: .secureEnclave, events: events)
        }
        // Only the wrap+commit half of create/migration may degrade to the software store (decision 4).
        // Once `wrapped.create` returns, the wrapped item is DURABLE in the Keychain (LOW 5, fix-20
        // audit): an unwrap failure past that point must fail loud too, never fall back, or the
        // fallback mints a SECOND key while the just-committed wrapped item silently orphans whatever
        // this session seals once a later launch unwraps it successfully and deletes the raw fallback key.
        let stored: KeyItemRecord
        var isMigration = false
        do {
            if let (rawRecord, _) = try mapped({ try raw.peekAcrossDomains() }) {
                let blob = try wrap.wrap(rawRecord.value)
                stored = try mapped({ try wrapped.create(KeyItemRecord(value: blob, generic: rawRecord.generic)) })
                isMigration = true
            } else {
                let key = SymmetricKey(size: .bits256)
                let keyID = UUID()
                let blob = try wrap.wrap(key.withUnsafeBytes { Data($0) })
                stored = try mapped({ try wrapped.create(KeyItemRecord(value: blob, generic: Data(keyID.uuidString.utf8))) })
            }
        } catch let error where Self.isSoftwareFallbackError(error) {
            // Fable-review FIX F(1): `isSoftwareFallbackError(error)` already proved `osStatus(from:)`
            // returns non-nil for this error (it's the same lookup, matched just above), so this guard
            // is unreachable in practice. A loud rethrow of the ORIGINAL error instead of `?? errSecMissingEntitlement`,
            // which would re-synthesize the exact kind of lying OSStatus fix-21 abolished elsewhere
            // (KeyError.migratedElsewhere, section F) if the two functions' invariant ever drifted.
            guard let status = Self.osStatus(from: error) else { throw error }
            let legacyReport = try legacy.loadOrCreateReporting()
            return MasterKeyLoadReport(
                key: legacyReport.key, keyID: legacyReport.keyID,
                provenance: .softwareFallback(status), events: events + legacyReport.events
            )
        }
        let unwrapped = try wrap.unwrap(stored.value)
        let keyID = try mapped({ try wrapped.validate(stored) })
        if isMigration { raw.cleanupAcrossBothDomains() }
        return MasterKeyLoadReport(key: SymmetricKey(data: unwrapped), keyID: keyID, provenance: .secureEnclave, events: events)
    }

    private func mapped<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as KeychainEngineError {
            throw Self.mapError(error)
        }
    }

    private static func mapError(_ error: KeychainEngineError) -> SecureEnclaveWrapError {
        switch error {
        case .status(let status): return .keychain(status)
        case .corrupt(let corruption): return .corruptItem(corruption)
        case .tombstoned: return .migratedElsewhere
        }
    }

    // MARK: - software-fallback recognition (decision 4)

    /// True only for a SE-PERMANENT-KEY create/lookup failure: `errSecMissingEntitlement` (unsigned /
    /// ad-hoc) or `errSecUnimplemented` (no SE token). Deliberately does NOT match `.keychain`/
    /// `.corruptItem`: a Keychain-item read fault or a corrupt item must fail loud, never be papered
    /// over by silently falling back to a software store that could mint a fresh key over history
    /// (that would resurrect finding 1 through the wrap-error door).
    private static func isSoftwareFallbackError(_ error: Error) -> Bool {
        guard let status = osStatus(from: error) else { return false }
        return status == errSecMissingEntitlement || status == errSecUnimplemented
    }

    private static func osStatus(from error: Error) -> OSStatus? {
        switch error {
        case let SecureEnclaveWrapError.keyCreateFailed(cfError),
             let SecureEnclaveWrapError.wrapFailed(cfError),
             let SecureEnclaveWrapError.unwrapFailed(cfError),
             let SecureEnclaveWrapError.accessControl(cfError):
            return cfError.map { OSStatus(CFErrorGetCode($0)) }
        default:
            return nil
        }
    }
}
#endif
