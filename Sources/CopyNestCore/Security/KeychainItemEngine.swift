// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation
import Security

/// A present item whose value/keyID does not parse (fix-20 section D, finding 5). Carries the
/// FIELD-SHAPE name only, never bytes, never a length. A corrupt item is committed state: it must
/// never be treated as absent (never minted over), so this rides its own case distinct from a real
/// OS-status failure.
public enum KeyItemCorruption: String, Sendable, Equatable {
    case missingValueData      // item present, kSecValueData absent/untyped
    case missingKeyID          // kSecAttrGeneric attribute absent
    case unparseableKeyID      // attribute present, not a UTF-8 UUID string
}

/// Internal error surface for `KeychainItemEngine`; each store maps this to its own public error enum
/// (`KeychainMasterKeyStore.KeyError` / `SecureEnclaveWrapError`) so callers never see this type.
enum KeychainEngineError: Error {
    case status(OSStatus)
    case corrupt(KeyItemCorruption)
    /// fix-21 C5: committed state the tombstone proves exists, which this process cannot read.
    /// Thrown by `failIfTombstoned()` and `create()`'s legacy-arm guard instead of a synthesized
    /// `.status(errSecMissingEntitlement)` -- a tombstone block is not an OS status, and the read
    /// never even ran.
    case tombstoned
}

/// The shared dual-domain Keychain item engine (fix-20 sections A/B/C/D), bound to one item's
/// coordinates. Both master-key stores drive their raw/wrapped coordinate through an instance of this
/// so committed-state resolution, race-safe creation, DP migration, and corruption detection are
/// implemented exactly once:
///
/// - `resolve()`: DP authoritative, migrates a legacy-only item into DP (add -> verify -> delete ->
///   tombstone, decision C3), fails loud (never absent) on a corrupt item or an unreadable-but-tombstoned
///   DP item (decision C5 / finding 1 at the DP door).
/// - `peekAcrossDomains()`: the same DP-then-legacy read, WITHOUT the migrate-to-DP side effect. Used
///   by `SecureEnclaveMasterKeyStore` to check for a raw item to lift, so the composite raw -> wrapped
///   migration writes the wrapped blob directly to DP with no intermediate legacy-wrapped state
///   (decision C6). Migrating the raw coordinate itself first would defeat that.
/// - `create()`: add-only (no delete precedes an add, decision B1), DP-first with legacy fallback on
///   any add failure (decision C4), duplicate-refetch convergence on `errSecDuplicateItem`.
/// - `cleanupAcrossBothDomains()`: best-effort, presence-gated delete (never issues a delete op when
///   nothing is there, which keeps steady-state paths write-free, per the migration matrix's "already
///   migrated" cell).
struct KeychainItemEngine {
    let client: KeychainItemClient
    let coordinates: ItemCoordinates
    /// fix-21 C3: which coordinate this engine drives ("raw"/"wrapped"), carried on the
    /// `dpMigrationDeferred` event so a report can name which key material's migration stalled.
    /// Defaults to "raw" (`KeychainMasterKeyStore`'s only engine); `SecureEnclaveMasterKeyStore`
    /// sets "wrapped" on its `wrappedEngine`.
    var role: String = "raw"
    /// fix-21 C3: optional metadata-only event sink, mirroring `CaptureCoordinator.onSkip` --
    /// default nil so the engine still imports no logger. Set on a per-call COPY (a value type) by
    /// `loadOrCreateReporting()`, never on the plain `loadOrCreate()` path's engine.
    var onEvent: ((KeyStoreEvent) -> Void)?

    private var tombstone: ItemCoordinates { tombstoneCoordinates(for: coordinates) }

    // MARK: - resolution

    /// Empirical correction (probe binary, ad-hoc signed, fix-20 audit): an unsigned process's DP
    /// PRESENCE/FETCH calls return `errSecItemNotFound` (-25300), which `SystemKeychainItemClient` maps
    /// to `.absent`, NOT `.error(errSecMissingEntitlement)`. Only DP ADDs return -34018. So `.absent`
    /// is the real-world shape a migrated-then-unsigned-run sees; both legacy-only fallthroughs below
    /// consult the tombstone via `failIfTombstoned()`, not only the `.error` arm.
    func resolve() throws -> (record: KeyItemRecord, keyID: UUID)? {
        switch client.presence(coordinates, domain: .dataProtection) {
        case .present:
            guard let dp = try fetchDomain(.dataProtection) else { return try resolveLegacyOnly() }
            let keyID = try validate(dp)
            cleanupIfPresent(in: .legacyFile)
            repairTombstoneIfAbsent(dp)
            return (dp, keyID)
        case .absent:
            return try resolveLegacyOnly()
        case .error(let status):
            if isDataProtectionUnreachable(status) {
                if try tombstoneBlocksFallthrough() { throw KeychainEngineError.status(status) }
                return try resolveLegacyOnly()
            }
            throw KeychainEngineError.status(status)
        }
    }

    func peekAcrossDomains() throws -> (record: KeyItemRecord, keyID: UUID)? {
        switch client.presence(coordinates, domain: .dataProtection) {
        case .present:
            guard let dp = try fetchDomain(.dataProtection) else { return try peekLegacyOnly() }
            return (dp, try validate(dp))
        case .absent:
            return try peekLegacyOnly()
        case .error(let status):
            if isDataProtectionUnreachable(status) {
                if try tombstoneBlocksFallthrough() { throw KeychainEngineError.status(status) }
                return try peekLegacyOnly()
            }
            throw KeychainEngineError.status(status)
        }
    }

    private func resolveLegacyOnly() throws -> (record: KeyItemRecord, keyID: UUID)? {
        guard let legacy = try fetchDomain(.legacyFile) else { return try failIfTombstoned() }
        _ = try validate(legacy)   // corrupt fails loud BEFORE any migration write is attempted
        let migrated = try migrateToDataProtection(legacy)
        return (migrated, try validate(migrated))
    }

    private func peekLegacyOnly() throws -> (record: KeyItemRecord, keyID: UUID)? {
        guard let legacy = try fetchDomain(.legacyFile) else { return try failIfTombstoned() }
        return (legacy, try validate(legacy))
    }

    /// Both legacy-only arms land here when the legacy domain is ALSO empty: before concluding
    /// "genuinely nothing here" (and letting a caller mint), check the tombstone. Present means
    /// committed state exists that this process cannot read: finding 1 reborn at the DP door,
    /// wherever DP fails to answer `.present` (decision A1).
    private func failIfTombstoned() throws -> (record: KeyItemRecord, keyID: UUID)? {
        if try tombstoneBlocksFallthrough() { throw KeychainEngineError.tombstoned }
        return nil
    }

    /// True when the tombstone proves committed state this process cannot read; THROWS (never returns
    /// false) when the tombstone read itself is indeterminate: an unreadable tombstone is no more proof
    /// of absence than an unreadable item coordinate is (decision A4).
    private func tombstoneBlocksFallthrough() throws -> Bool {
        switch client.presence(tombstone, domain: .legacyFile) {
        case .present: return true
        case .absent: return false
        case .error(let status): throw KeychainEngineError.status(status)
        }
    }

    /// Re-writes the tombstone if it went missing (decision B): a crash between the legacy delete and
    /// the tombstone write, or a swallowed `try?` tombstone add, would otherwise leave a DP-committed
    /// item with no tombstone: exactly the gap an unsigned run's DP-`.absent` read would silently mint
    /// over. Presence-gated so the steady state (tombstone already there) issues no legacy-domain write.
    private func repairTombstoneIfAbsent(_ record: KeyItemRecord) {
        guard client.presence(tombstone, domain: .legacyFile) == .absent else { return }
        try? client.add(KeyItemRecord(value: record.generic, generic: Data()), tombstone, domain: .legacyFile)
    }

    /// Migration ordering (decision C3): add -> read-back verify -> delete-last, gated on a byte-equal
    /// verify. Any failure (add or verify) deletes nothing and returns the still-authoritative legacy
    /// record; nothing is lost, nothing retries destructively.
    private func migrateToDataProtection(_ legacy: KeyItemRecord) throws -> KeyItemRecord {
        do {
            try client.add(legacy, coordinates, domain: .dataProtection)
        } catch {
            // DP unreachable or any other add fault: stay on legacy, retry next launch. fix-21 C3:
            // when the fault carries a real OSStatus, report it (metadata only: role + status,
            // never key material) so a report-consuming caller can log the deferred migration.
            if case KeychainClientError.status(let status) = error {
                onEvent?(.dpMigrationDeferred(role: role, status: status))
            }
            return legacy
        }
        guard let readBack = try? client.fetch(coordinates, domain: .dataProtection), readBack == legacy else {
            try? client.delete(coordinates, domain: .dataProtection)   // no divergent twins
            return legacy
        }
        try? client.delete(coordinates, domain: .legacyFile)
        try? client.add(KeyItemRecord(value: legacy.generic, generic: Data()), tombstone, domain: .legacyFile)
        return legacy
    }

    // MARK: - creation (decision B: add-only, duplicate-refetch converges)

    func create(_ record: KeyItemRecord) throws -> KeyItemRecord {
        try create(record, in: .dataProtection, fallback: { try self.create(record, in: .legacyFile, fallback: nil) })
    }

    private func create(_ record: KeyItemRecord, in domain: KeychainDomain,
                        fallback: (() throws -> KeyItemRecord)?) throws -> KeyItemRecord {
        if domain == .legacyFile {
            // Defense-in-depth (decision A3): resolve()/peekAcrossDomains() already fail loud on a
            // tombstoned-but-unreadable item before create() is ever reached; this guards the race
            // window between that check and this add. Never mint a duplicate legacy key over state the
            // tombstone proves is already committed in DP.
            if try tombstoneBlocksFallthrough() { throw KeychainEngineError.tombstoned }
        }
        do {
            try client.add(record, coordinates, domain: domain)
            if domain == .dataProtection {
                // A tombstone marks every item actually committed to DP (fresh or migrated). Without
                // it a later unsigned run sees "DP unreachable, nothing here" and mints a duplicate key.
                try? client.add(KeyItemRecord(value: record.generic, generic: Data()), tombstone, domain: .legacyFile)
            }
            return record
        } catch KeychainClientError.status(let status) {
            if status == errSecDuplicateItem {
                if let winner = try fetchDomain(domain) { return winner }
                throw KeychainEngineError.status(errSecDuplicateItem)
            }
            if let fallback, isDataProtectionUnreachable(status) {
                return try fallback()
            }
            throw KeychainEngineError.status(status)
        }
    }

    // MARK: - cleanup

    func cleanupAcrossBothDomains() {
        cleanupIfPresent(in: .dataProtection)
        cleanupIfPresent(in: .legacyFile)
    }

    private func cleanupIfPresent(in domain: KeychainDomain) {
        if client.presence(coordinates, domain: domain) == .present {
            try? client.delete(coordinates, domain: domain)
        }
    }

    // MARK: - shared reads / validation

    private func fetchDomain(_ domain: KeychainDomain) throws -> KeyItemRecord? {
        do {
            return try client.fetch(coordinates, domain: domain)
        } catch KeychainClientError.status(let status) {
            throw KeychainEngineError.status(status)
        }
    }

    /// The corruptItem split (decision D): a present item's `value`/`generic` must parse, or this
    /// throws the field-shape name, never `errSecSuccess` inside an error, never treated as absent.
    func validate(_ record: KeyItemRecord) throws -> UUID {
        guard !record.value.isEmpty else { throw KeychainEngineError.corrupt(.missingValueData) }
        guard !record.generic.isEmpty else { throw KeychainEngineError.corrupt(.missingKeyID) }
        guard let idString = String(data: record.generic, encoding: .utf8),
              let keyID = UUID(uuidString: idString) else {
            throw KeychainEngineError.corrupt(.unparseableKeyID)
        }
        return keyID
    }
}

/// The production-service guard (fix-20 section E, layer 2: a DEBUG-only backstop behind the
/// compile-time removal of defaulted service/account identifiers). Forbidden only when BOTH: the
/// process runs under XCTest (`XCTestConfigurationFilePath`/`XCTestBundlePath` in the injected
/// environment) AND the identifiers are one of the production coordinate pairs. `make run` is a DEBUG
/// build but not XCTest, so it constructs production stores freely; a release build compiles the
/// check out entirely.
public enum KeychainGuard {
    public static func isForbiddenTestConstruction(service: String, account: String,
                                                    environment: [String: String]) -> Bool {
        guard environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil else {
            return false
        }
        return MasterKeyStoreFactory.productionCoordinates.contains {
            $0.service == service && $0.account == account
        }
    }

    #if DEBUG
    /// Layer-2 backstop closing the bypass the production-identifier convenience inits' guard misses
    /// (fix-20 audit MEDIUM 3): those inits guard themselves, but the client-INJECTING inits (which the
    /// factory, and any other caller, reaches directly with a REAL `SystemKeychainItemClient`) carry no
    /// guard at all, so a test that constructs a store that way at production coordinates touches the
    /// real Keychain silently. Fires only when a REAL client meets production coordinates under XCTest;
    /// a fake client, non-production coordinates, or a non-XCTest process (`make run`) all pass through.
    static func assertNotForbidden(client: KeychainItemClient, coordinates: ItemCoordinates) {
        guard client is SystemKeychainItemClient else { return }
        precondition(!isForbiddenTestConstruction(service: coordinates.service, account: coordinates.account,
                                                   environment: ProcessInfo.processInfo.environment),
                    "a real SystemKeychainItemClient was constructed with a production Keychain identifier under XCTest")
    }
    #endif
}
#endif
