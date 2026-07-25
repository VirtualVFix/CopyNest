// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation
import Security
import CryptoKit

public protocol MasterKeyStoring: Sendable {
    func loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID)
    /// fix-21 C3/F6, hardened by the Fable-review FIX A: a PROTOCOL REQUIREMENT, not just an extension
    /// method. A call through the `MasterKeyStoring` existential (exactly how `AppDelegate.bootstrap()`
    /// calls it, via `MasterKeyStoreFactory.make() -> MasterKeyStoring`) only dispatches dynamically to a
    /// concrete override -- via the protocol witness table -- when the method is part of the protocol
    /// itself. As a bare extension method it is NOT in the witness table, so the call statically binds to
    /// the extension's default body regardless of the runtime type, silently skipping both stores'
    /// truthful overrides. See `MasterKeyReportingTests.testReportingThroughTheExistentialDispatchesToTheConcreteOverride`.
    func loadOrCreateReporting() throws -> MasterKeyLoadReport
}

/// Where the master key actually came from THIS launch (fix-21 C3/C4/F6). Truthful by
/// construction: unlike the old "keyStore is SecureEnclaveMasterKeyStore" type-check (which
/// reports the FACTORY's selection, not what `loadOrCreate` actually did), this is derived from
/// which arm of the resolve/create logic actually ran.
public enum KeyProvenance: Equatable, Sendable {
    /// The permanent Secure Enclave key wrapped/unwrapped the master key this launch.
    case secureEnclave
    /// The software (raw-key) store is the ONLY store in play (no SE hardware, or the older
    /// Intel/no-SE-token machine `MasterKeyStoreFactory` routes to it for).
    case software
    /// The SE store degraded to the software store this launch (a signing/entitlement gap, e.g.
    /// `errSecMissingEntitlement` in an unsigned/ad-hoc binary), carrying the OSStatus that
    /// triggered the fallback.
    case softwareFallback(OSStatus)
}

/// A metadata-only key-store event, collected via `KeychainItemEngine.onEvent` (fix-21 C3). Never
/// key material, never ciphertext.
public enum KeyStoreEvent: Equatable, Sendable {
    /// A legacy-only item could not migrate into the data-protection keychain this launch (the
    /// `-34018` dev-loop steady state under `swift test`/`make run`, or a genuine DP fault).
    /// `role` names which coordinate ("raw"/"wrapped"); `status` is the OSStatus that blocked the
    /// DP add. Log-only, `.info`: self-heals by retry on the next launch, never a notice (a notice
    /// here would be alarm-fatigue spam in the unsigned dev loop and cry wolf in the field).
    case dpMigrationDeferred(role: String, status: OSStatus)
}

/// The richer result of a key load: the key/keyID `loadOrCreate()` already returns, plus truthful
/// provenance and any metadata-only events the engine collected along the way.
public struct MasterKeyLoadReport: Sendable {
    public let key: SymmetricKey
    public let keyID: UUID
    public let provenance: KeyProvenance
    public let events: [KeyStoreEvent]

    public init(key: SymmetricKey, keyID: UUID, provenance: KeyProvenance, events: [KeyStoreEvent]) {
        self.key = key
        self.keyID = keyID
        self.provenance = provenance
        self.events = events
    }
}

public extension MasterKeyStoring {
    /// Default: wraps the existing `loadOrCreate()` (unchanged, ~1200-test surface untouched),
    /// deriving provenance from the concrete type with no events. Stores that can report richer
    /// truth (the SE store's fallback arm, the software store's DP-migration-deferred events)
    /// override this with their own implementation; `AppDelegate.bootstrap()` is the only caller
    /// that switches to the reporting call.
    func loadOrCreateReporting() throws -> MasterKeyLoadReport {
        let (key, keyID) = try loadOrCreate()
        let provenance: KeyProvenance = self is SecureEnclaveMasterKeyStore ? .secureEnclave : .software
        return MasterKeyLoadReport(key: key, keyID: keyID, provenance: provenance, events: [])
    }
}

/// fix-21 D: the release-vs-DEBUG gate for the `secureEnclaveFallback` advisory, as a pure function
/// of (provenance, isDebugBuild) so it unit-tests without a build-flag-dependent environment. This
/// direction is release-LOUDER (a release build posts strictly more than DEBUG), so it satisfies
/// the CLAUDE.md §6 no-debug-weakening rule rather than bending it: the DEBUG arm silences only a
/// notice about the unconditional dev-loop steady state (the permanent SE key always returns
/// `-34018` under `swift test`/`make run`), and no release path can turn the notice off.
public func secureEnclaveFallbackNoticeShouldPost(provenance: KeyProvenance, isDebugBuild: Bool) -> Bool {
    guard case .softwareFallback = provenance else { return false }
    return !isDebugBuild
}

/// Software (raw-key) master-key store: the 256-bit key sits in the Keychain unwrapped. Drives its
/// coordinate through `KeychainItemEngine`, which supplies committed-state resolution (DP-authoritative,
/// migrating a legacy-only item into DP), race-safe add-first creation, and truthful corruption
/// detection (fix-20 sections B/C/D); this class only maps that engine's result onto `SymmetricKey`.
public final class KeychainMasterKeyStore: MasterKeyStoring, @unchecked Sendable {
    private let engine: KeychainItemEngine
    var coordinates: ItemCoordinates { engine.coordinates }

    /// Production-identifier convenience init: builds a real `SystemKeychainItemClient()`. Guarded
    /// (DEBUG-only) against being pointed at the production Keychain item from under XCTest (fix-20
    /// section E; finding 3), the identifiers have no default, so this can never be reached silently.
    public init(service: String, account: String) {
        #if DEBUG
        precondition(!KeychainGuard.isForbiddenTestConstruction(
            service: service, account: account, environment: ProcessInfo.processInfo.environment),
            "KeychainMasterKeyStore constructed with a production Keychain identifier under XCTest")
        #endif
        self.engine = KeychainItemEngine(client: SystemKeychainItemClient(),
                                          coordinates: ItemCoordinates(service: service, account: account))
    }

    /// Test/factory seam: an explicit client + coordinates. A fake client pointed at production-shaped
    /// coordinates touches nothing real, so this stays unguarded for fakes; the DEBUG-only backstop
    /// (fix-20 audit MEDIUM 3) fires only when the caller hands in a REAL `SystemKeychainItemClient` at
    /// production coordinates under XCTest: the bypass the production-convenience init's own guard
    /// above cannot see, since the factory reaches this init directly.
    init(client: KeychainItemClient, coordinates: ItemCoordinates) {
        #if DEBUG
        KeychainGuard.assertNotForbidden(client: client, coordinates: coordinates)
        #endif
        self.engine = KeychainItemEngine(client: client, coordinates: coordinates)
    }

    public func loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID) {
        try load(using: engine)
    }

    /// fix-21 C3: reports truthful `.software` provenance plus any `KeyStoreEvent`s the engine
    /// collects (the DP-migration-deferred arm) while resolving/creating over a reporting-enabled
    /// COPY of `engine` (a value type, so `engine.onEvent` is untouched for the plain
    /// `loadOrCreate()` path -- no shared mutable state between the two calls).
    public func loadOrCreateReporting() throws -> MasterKeyLoadReport {
        var events: [KeyStoreEvent] = []
        var reportingEngine = engine
        reportingEngine.onEvent = { events.append($0) }
        let (key, keyID) = try load(using: reportingEngine)
        return MasterKeyLoadReport(key: key, keyID: keyID, provenance: .software, events: events)
    }

    private func load(using engine: KeychainItemEngine) throws -> (key: SymmetricKey, keyID: UUID) {
        do {
            if let (record, keyID) = try engine.resolve() {
                return (SymmetricKey(data: record.value), keyID)
            }
            return try createFirstKey(using: engine)
        } catch let error as KeychainEngineError {
            throw Self.mapError(error)
        }
    }

    private func createFirstKey(using engine: KeychainItemEngine) throws -> (key: SymmetricKey, keyID: UUID) {
        let key = SymmetricKey(size: .bits256)
        let keyID = UUID()
        let record = KeyItemRecord(value: key.withUnsafeBytes { Data($0) }, generic: Data(keyID.uuidString.utf8))
        let stored = try engine.create(record)
        let storedKeyID = try engine.validate(stored)
        return (SymmetricKey(data: stored.value), storedKeyID)
    }

    private static func mapError(_ error: KeychainEngineError) -> KeyError {
        switch error {
        case .status(let status): return .keychainFailure(status)
        case .corrupt(let corruption): return .corruptItem(corruption)
        case .tombstoned: return .migratedElsewhere
        }
    }

    public enum KeyError: Error {
        case keychainFailure(OSStatus)
        case corruptItem(KeyItemCorruption)
        /// fix-21 C5: committed state exists (the tombstone proves it) that this process cannot
        /// read. Replaces a synthesized `keychainFailure(errSecMissingEntitlement)`, which lied --
        /// the read never even ran. Fail-loud + no-mint, unchanged; only the error SHAPE is truthful.
        case migratedElsewhere
    }
}

/// Fable-review FIX D: `bootstrap()`'s catch is a bare `NSApp.presentError(error)`, so a truthful
/// message must live on the error itself. `.migratedElsewhere` is the one arm worth a dedicated
/// remedy (a signing/entitlement fact the user can act on); the other cases keep `nil` (the default
/// NSError presentation), unchanged. Metadata only: a fixed string, no OSStatus, no key material.
extension KeychainMasterKeyStore.KeyError: LocalizedError {
    public var errorDescription: String? {
        guard case .migratedElsewhere = self else { return nil }
        return "History was moved to protected storage by a signed install. Run the signed CopyNest app."
    }
}
#endif
