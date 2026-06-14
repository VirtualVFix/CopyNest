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
    func rotate() throws -> (key: SymmetricKey, keyID: UUID)
}

public final class KeychainMasterKeyStore: MasterKeyStoring, @unchecked Sendable {
    private let service: String
    private let account: String

    public init(service: String = "ai.copynest.MasterKey", account: String = "primary") {
        self.service = service
        self.account = account
    }

    public func loadOrCreate() throws -> (key: SymmetricKey, keyID: UUID) {
        if let existing = try fetch() { return existing }
        return try rotate()
    }

    public func rotate() throws -> (key: SymmetricKey, keyID: UUID) {
        let key = SymmetricKey(size: .bits256)
        let keyID = UUID()
        try store(key: key, keyID: keyID)
        return (key, keyID)
    }

    private func fetch() throws -> (SymmetricKey, UUID)? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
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
            throw KeyError.keychainFailure(status)
        }
        return (SymmetricKey(data: data), keyID)
    }

    /// Read the legacy RAW master key + its keyID (the migration source for the SE store).
    /// Thin wrapper over the private `fetch()`; returns nil if no raw item is present.
    func fetchRaw() throws -> (key: SymmetricKey, keyID: UUID)? {
        try fetch()
    }

    /// Delete the legacy RAW item after it has been re-wrapped (the LAST migration step).
    /// `errSecItemNotFound` is treated as success so the migration stays idempotent.
    func deleteRaw() throws {
        let delete: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let status = SecItemDelete(delete as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeyError.keychainFailure(status)
        }
    }

    private func store(key: SymmetricKey, keyID: UUID) throws {
        let delete: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(delete as CFDictionary)

        let data = key.withUnsafeBytes { Data($0) }
        let add: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrGeneric as String: Data(keyID.uuidString.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            kSecValueData as String: data
        ]
        let status = SecItemAdd(add as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw KeyError.keychainFailure(status)
        }
    }

    public enum KeyError: Error {
        case keychainFailure(OSStatus)
    }
}
#endif
