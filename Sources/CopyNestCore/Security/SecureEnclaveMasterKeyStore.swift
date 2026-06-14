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
/// Runtime fallback (decision 4): the availability probe succeeds on SE hardware even when unsigned,
/// but creating the PERMANENT key returns `-34018` (`errSecMissingEntitlement`) from any
/// non-properly-signed binary (`swift test`, `make run`). So `loadOrCreate()`/`rotate()` catch that
/// case (and `errSecUnimplemented`, no SE token) and degrade to the software `KeychainMasterKeyStore`
/// — the raw-key path, unchanged, so the unbundled smoke run keeps working and never throws on launch.
public final class SecureEnclaveMasterKeyStore: MasterKeyStoring, @unchecked Sendable {
    private let wrap: KeyWrapping
    private let wrappedService: String   // "ai.copynest.MasterKey.wrapped"
    private let account: String          // "primary"
    private let legacy: KeychainMasterKeyStore  // raw-item reader/deleter (migration source) + SW fallback

    public init(wrap: KeyWrapping = SecureEnclaveKeyWrap(),
                wrappedService: String = "ai.copynest.MasterKey.wrapped",
                account: String = "primary",
                legacy: KeychainMasterKeyStore = KeychainMasterKeyStore()) {
        self.wrap = wrap
        self.wrappedService = wrappedService
        self.account = account
        self.legacy = legacy
    }

    public static func isAvailable() -> Bool { SecureEnclaveProbe.isAvailable() }

    public func loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID) {
        // 1) Steady state: a wrapped item proves the SE path was already committed. FAIL LOUD if its
        // unwrap fails — never fall back to the software store here, because that would find no raw
        // item and mint a NEW key+keyID, silently orphaning all SE-wrapped history and downgrading to
        // an unwrapped key at rest. A loud throw is the correct outcome over silent data loss.
        if let (blob, keyID) = try fetchWrapped() {
            let raw = try wrap.unwrap(blob)                  // throws on any failure; no software fallback here
            // If an earlier migration crashed AFTER storeWrapped but BEFORE deleteRaw, the raw,
            // UNWRAPPED master key would otherwise sit in the Keychain forever. Best-effort clean-up;
            // idempotent (deleteRaw treats not-found as success) and never fails the load.
            try? legacy.deleteRaw()
            return (SymmetricKey(data: raw), keyID)
        }
        // Only the create/migration paths (no wrapped item yet) may degrade to the software store.
        do {
            // 2) Migration: a legacy RAW item exists → lift it, wrap PRESERVING keyID, store, delete raw.
            if let (rawKey, keyID) = try legacy.fetchRaw() {
                let rawData = rawKey.withUnsafeBytes { Data($0) }
                let blob = try wrap.wrap(rawData)            // creates the SE key if needed
                try storeWrapped(blob: blob, keyID: keyID)   // durable BEFORE the raw delete (crash-safe)
                try legacy.deleteRaw()                       // last step — raw never lost before wrapped is written
                return (rawKey, keyID)                       // keyID + key material byte-identical → AAD unchanged
            }
            // 3) Fresh install: mint a new master key + keyID, wrap, store.
            return try rotate()
        } catch let error where Self.isSoftwareFallbackError(error) {
            // Unsigned on SE hardware (or no SE token): the permanent key can't be created here.
            // Degrade to the software store — the raw-key path, unchanged. Do NOT migrate or delete.
            return try legacy.loadOrCreate()
        }
    }

    public func rotate() throws -> (key: SymmetricKey, keyID: UUID) {
        do {
            let key = SymmetricKey(size: .bits256)
            let keyID = UUID()
            let blob = try wrap.wrap(key.withUnsafeBytes { Data($0) })
            try storeWrapped(blob: blob, keyID: keyID)
            return (key, keyID)
        } catch let error where Self.isSoftwareFallbackError(error) {
            return try legacy.rotate()
        }
    }

    // MARK: - software-fallback recognition (decision 4)

    /// True for the SE-create/lookup failures that mean "this binary can't use the permanent SE key":
    /// `errSecMissingEntitlement` (`-34018`, unsigned / ad-hoc) and `errSecUnimplemented` (no SE token).
    /// Any other error is a real fault and propagates.
    private static func isSoftwareFallbackError(_ error: Error) -> Bool {
        guard let status = osStatus(from: error) else { return false }
        return status == errSecMissingEntitlement || status == errSecUnimplemented
    }

    /// Pull the `OSStatus` out of a wrap error: `keyCreateFailed`/`wrapFailed`/`unwrapFailed` carry a
    /// `CFError` whose code is the underlying status; `keychain` carries the status directly.
    private static func osStatus(from error: Error) -> OSStatus? {
        switch error {
        case let SecureEnclaveWrapError.keyCreateFailed(cfError),
             let SecureEnclaveWrapError.wrapFailed(cfError),
             let SecureEnclaveWrapError.unwrapFailed(cfError),
             let SecureEnclaveWrapError.accessControl(cfError):
            return cfError.map { OSStatus(CFErrorGetCode($0)) }
        case let SecureEnclaveWrapError.keychain(status):
            return status
        default:
            return nil
        }
    }

    // MARK: - wrapped generic-password item (distinct service so half-migrated state is unambiguous)

    /// Mirrors `KeychainMasterKeyStore.fetch` but reads the 113-byte wrapped blob under the wrapped
    /// service rather than the raw key.
    private func fetchWrapped() throws -> (Data, UUID)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: wrappedService,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess,
              let dict = item as? [String: Any],
              let data = dict[kSecValueData as String] as? Data,
              let generic = dict[kSecAttrGeneric as String] as? Data,
              let idString = String(data: generic, encoding: .utf8),
              let keyID = UUID(uuidString: idString)
        else {
            throw SecureEnclaveWrapError.keychain(status)
        }
        return (data, keyID)
    }

    /// Mirrors `KeychainMasterKeyStore.store`: delete-then-add the wrapped blob + keyID under the
    /// wrapped service, `WhenUnlockedThisDeviceOnly` (same accessibility class as the raw key today).
    private func storeWrapped(blob: Data, keyID: UUID) throws {
        let delete: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: wrappedService,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(delete as CFDictionary)

        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: wrappedService,
            kSecAttrAccount as String: account,
            kSecAttrGeneric as String: Data(keyID.uuidString.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: blob
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SecureEnclaveWrapError.keychain(status)
        }
    }
}
#endif
