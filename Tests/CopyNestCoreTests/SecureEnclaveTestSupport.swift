// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation
import Security
@testable import CopyNestCore

/// Deterministic, reversible stand-in for the real Secure-Enclave ECIES wrap. It prepends a marker
/// byte and XORs the rest with a fixed pad, so `unwrap(wrap(x)) == x` for any input, the wrapped
/// blob is never equal to the raw bytes, and there is no SE / entitlement / randomness in play. This
/// is exactly the "fake provider" the plan calls for: it drives the store's migration/resolution
/// ordering without touching hardware.
struct FakeKeyWrap: KeyWrapping {
    /// A marker byte so a wrapped blob is distinguishable from raw key bytes in assertions.
    private static let marker: UInt8 = 0xC7
    private let pad: UInt8

    init(pad: UInt8 = 0x5A) { self.pad = pad }

    func wrap(_ keyMaterial: Data) throws -> Data {
        var out = Data([Self.marker])
        out.append(contentsOf: keyMaterial.map { $0 ^ pad })
        return out
    }

    func unwrap(_ wrapped: Data) throws -> Data {
        guard let first = wrapped.first, first == Self.marker else {
            throw SecureEnclaveWrapError.unwrapFailed(nil)
        }
        return Data(wrapped.dropFirst().map { $0 ^ pad })
    }
}

/// A `KeyWrapping` whose `wrap`/`unwrap` fail exactly as the real permanent-SE-key create fails in an
/// unsigned binary: a `SecureEnclaveWrapError.keyCreateFailed` carrying a `CFError` whose code is the
/// given `OSStatus`. The store's `isSoftwareFallbackError` reads that code via `CFErrorGetCode`, so
/// `errSecMissingEntitlement` (-34018) / `errSecUnimplemented` drive the runtime software fallback
/// while any other status (e.g. `errSecParam`) propagates as a real fault.
struct FailingKeyWrap: KeyWrapping {
    let status: OSStatus
    /// When false, `wrap` succeeds (via a reversible fake) and only `unwrap` fails — used to model a
    /// committed steady state whose unwrap dies with a fallback-matched OSStatus.
    var failsOnWrap: Bool = true

    func wrap(_ keyMaterial: Data) throws -> Data {
        if failsOnWrap { throw Self.makeError(status) }
        return try FakeKeyWrap().wrap(keyMaterial)
    }

    func unwrap(_ wrapped: Data) throws -> Data { throw Self.makeError(status) }

    static func makeError(_ status: OSStatus) -> Error {
        let cfError = CFErrorCreate(kCFAllocatorDefault, NSOSStatusErrorDomain as CFString, CFIndex(status), nil)
        return SecureEnclaveWrapError.keyCreateFailed(cfError)
    }
}

// MARK: - test-scoped generic-password Keychain helpers (UUID-suffixed services; teardown-deleted)

/// Read the `kSecValueData` blob for a test-scoped generic-password item, or nil if absent.
func readGenericPassword(service: String, account: String) -> Data? {
    let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecReturnData as String: true,
        kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var item: CFTypeRef?
    let status = SecItemCopyMatching(query as CFDictionary, &item)
    return status == errSecSuccess ? item as? Data : nil
}

/// Plant a wrapped blob + keyID directly, used to simulate a half-migrated (crash) state.
func writeGenericPassword(service: String, account: String, blob: Data, keyID: UUID) {
    let delete: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account
    ]
    SecItemDelete(delete as CFDictionary)
    let add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrGeneric as String: Data(keyID.uuidString.utf8),
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecValueData as String: blob
    ]
    SecItemAdd(add as CFDictionary, nil)
}

/// Plant a generic-password item whose `kSecAttrGeneric` (keyID) attribute is missing or holds
/// non-UUID bytes: the "present but unparseable" corrupt-item shape from finding 5. `generic == nil`
/// omits the attribute entirely (missing keyID); a non-UUID `Data` plants an unparseable keyID.
/// The item still carries `kSecValueData`, so the store's read matches (`errSecSuccess`) and the
/// failure is purely the keyID parse, which is exactly what today's lying error mislabels.
func writeCorruptGenericPassword(service: String, account: String, value: Data, generic: Data?) {
    let delete: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account
    ]
    SecItemDelete(delete as CFDictionary)
    var add: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account,
        kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        kSecValueData as String: value
    ]
    if let generic { add[kSecAttrGeneric as String] = generic }
    SecItemAdd(add as CFDictionary, nil)
}

/// Remove a test-scoped generic-password item (teardown). Ignores `errSecItemNotFound`.
func deleteGenericPassword(service: String, account: String) {
    let delete: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: service,
        kSecAttrAccount as String: account
    ]
    SecItemDelete(delete as CFDictionary)
}
#endif
