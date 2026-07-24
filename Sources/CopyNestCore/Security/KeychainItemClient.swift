// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation
import Security

/// The two Keychain "worlds" an item can live in (fix-20 section C). `dataProtection` sets
/// `kSecUseDataProtectionKeychain`, where `ThisDeviceOnly` accessibility is actually enforced, but
/// which an unsigned process (`swift test`, `make run`) can never fully use. Empirically (probe
/// binary, ad-hoc signed, fix-20 audit correction): only a DP ADD returns `errSecMissingEntitlement`
/// (-34018); DP presence/fetch reads instead return `errSecItemNotFound` (-25300), mapped below to
/// `.absent`, not `.error`. `KeychainItemEngine`/`MasterKeyStoreFactory` consult the tombstone on
/// EITHER shape, not only the `.error` one. `legacyFile` is today's unconditional keychain, always
/// reachable.
public enum KeychainDomain: Sendable, Equatable, CustomStringConvertible {
    case dataProtection
    case legacyFile

    public var description: String {
        switch self {
        case .dataProtection: return "dataProtection"
        case .legacyFile: return "legacyFile"
        }
    }
}

/// A generic-password item's identity: `kSecAttrService` + `kSecAttrAccount`. Production coordinates
/// live only in `MasterKeyStoreFactory` (section E); every other coordinate here is test-scoped.
public struct ItemCoordinates: Sendable, Equatable {
    public let service: String
    public let account: String

    public init(service: String, account: String) {
        self.service = service
        self.account = account
    }
}

/// A generic-password item's payload: `kSecValueData` (the key/blob bytes) + `kSecAttrGeneric` (the
/// keyID string bytes). An absent attribute is represented as empty `Data`, never as an optional:
/// both the fake and the real client normalise a missing attribute to `Data()` so `KeychainItemEngine`
/// has one corruption-detection path (fix-20 section D).
public struct KeyItemRecord: Sendable, Equatable {
    public let value: Data
    public let generic: Data

    public init(value: Data, generic: Data) {
        self.value = value
        self.generic = generic
    }
}

/// The result of a metadata-only existence check, never reads `kSecValueData`.
public enum ItemPresence: Sendable, Equatable {
    case present
    case absent
    case error(OSStatus)
}

/// Errors a `KeychainItemClient` throws. `status` always carries a real, non-`errSecSuccess` OSStatus;
/// a successful-but-unparseable read is `KeychainItemEngine`'s `corruptItem`, never this.
public enum KeychainClientError: Error, Sendable {
    case status(OSStatus)
}

/// The narrow seam every Keychain access in `CopyNestCore` goes through (fix-20 section E). The real
/// implementation (`SystemKeychainItemClient`) is the only file that spells
/// `kSecUseDataProtectionKeychain`; `FakeKeychainItemClient` (test-only) is an in-memory two-domain
/// dict that makes every ordering/migration/corruption behavior a deterministic unit test.
public protocol KeychainItemClient: Sendable {
    func fetch(_ coords: ItemCoordinates, domain: KeychainDomain) throws -> KeyItemRecord?
    func presence(_ coords: ItemCoordinates, domain: KeychainDomain) -> ItemPresence
    func add(_ record: KeyItemRecord, _ coords: ItemCoordinates, domain: KeychainDomain) throws
    func delete(_ coords: ItemCoordinates, domain: KeychainDomain) throws
}

/// The companion legacy-file tombstone coordinate for a migrated item (`<service>.dpMigrated`,
/// section C decision 5). Its value carries the keyID STRING only, metadata, never key material.
func tombstoneCoordinates(for coords: ItemCoordinates) -> ItemCoordinates {
    ItemCoordinates(service: coords.service + ".dpMigrated", account: coords.account)
}

/// The one status that means "this process cannot reach the data-protection keychain" (section C:
/// matches `errSecMissingEntitlement` by code, mirroring feature-11's accepted fallback-code matching).
func isDataProtectionUnreachable(_ status: OSStatus) -> Bool {
    status == errSecMissingEntitlement
}

/// Thin real `SecItem*` wrapper, the only file in the module that spells
/// `kSecUseDataProtectionKeychain`. Presence checks request no attributes/data (metadata only); the
/// real DP keychain deterministically fails every call with `errSecMissingEntitlement` from an
/// unsigned process (reads included), which `KeychainItemEngine` recognises via
/// `isDataProtectionUnreachable`.
public struct SystemKeychainItemClient: KeychainItemClient {
    public init() {}

    public func presence(_ coords: ItemCoordinates, domain: KeychainDomain) -> ItemPresence {
        var query = baseQuery(coords, domain: domain)
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        switch status {
        case errSecSuccess: return .present
        case errSecItemNotFound: return .absent
        default: return .error(status)
        }
    }

    public func fetch(_ coords: ItemCoordinates, domain: KeychainDomain) throws -> KeyItemRecord? {
        var query = baseQuery(coords, domain: domain)
        query[kSecReturnAttributes as String] = true
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw KeychainClientError.status(status) }
        let dict = item as? [String: Any]
        let value = dict?[kSecValueData as String] as? Data ?? Data()
        let generic = dict?[kSecAttrGeneric as String] as? Data ?? Data()
        return KeyItemRecord(value: value, generic: generic)
    }

    public func add(_ record: KeyItemRecord, _ coords: ItemCoordinates, domain: KeychainDomain) throws {
        var query = baseQuery(coords, domain: domain)
        query[kSecAttrGeneric as String] = record.generic
        query[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        query[kSecValueData as String] = record.value
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else { throw KeychainClientError.status(status) }
    }

    public func delete(_ coords: ItemCoordinates, domain: KeychainDomain) throws {
        let query = baseQuery(coords, domain: domain)
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainClientError.status(status)
        }
    }

    private func baseQuery(_ coords: ItemCoordinates, domain: KeychainDomain) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: coords.service,
            kSecAttrAccount as String: coords.account
        ]
        if domain == .dataProtection {
            query[kSecUseDataProtectionKeychain as String] = true
        }
        return query
    }
}
#endif
