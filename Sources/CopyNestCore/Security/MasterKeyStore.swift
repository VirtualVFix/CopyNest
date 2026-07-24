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
        do {
            if let (record, keyID) = try engine.resolve() {
                return (SymmetricKey(data: record.value), keyID)
            }
            return try createFirstKey()
        } catch let error as KeychainEngineError {
            throw Self.mapError(error)
        }
    }

    private func createFirstKey() throws -> (key: SymmetricKey, keyID: UUID) {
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
        }
    }

    public enum KeyError: Error {
        case keychainFailure(OSStatus)
        case corruptItem(KeyItemCorruption)
    }
}
#endif
