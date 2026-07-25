// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import Foundation
import Security
import CryptoKit

/// The Secure-Enclave wrap seam. Injected into `SecureEnclaveMasterKeyStore` so the store's
/// migration/resolution logic stays headless-testable (a fake does a deterministic transform),
/// while the real impl runs the actual SE key create/lookup + ECIES wrap/unwrap. Mirrors the
/// `ScreenRecordingDetector` split: the live OS edge is one impl, the decision is tested through a fake.
public protocol KeyWrapping: Sendable {
    /// Wrap raw key material with the SE public key (creates the permanent SE key on first call).
    func wrap(_ keyMaterial: Data) throws -> Data
    /// Unwrap a previously wrapped blob inside the enclave (looks up the permanent SE key).
    func unwrap(_ wrapped: Data) throws -> Data
}

/// Errors surfaced by the real SE wrapper. `keyCreateFailed`/`keychain` carry the `OSStatus` /
/// `CFError` so the store can recognise the `-34018` (missing entitlement) and `errSecUnimplemented`
/// (no SE token) cases that trigger the software fallback.
public enum SecureEnclaveWrapError: Error {
    case accessControl(CFError?)
    case keyCreateFailed(CFError?)
    case keyMissing
    case noPublicKey
    case algorithmUnsupported
    case wrapFailed(CFError?)
    case unwrapFailed(CFError?)
    case keychain(OSStatus)
    /// A present wrapped item whose value/keyID does not parse (fix-20 section D). Never
    /// `errSecSuccess` riding inside `.keychain`: a corrupt read is its own case, and fails loud the
    /// same as an unwrap failure: never treated as absent, never minted over.
    case corruptItem(KeyItemCorruption)
    /// fix-21 C5: committed state exists (the tombstone proves it) that this process cannot read.
    /// Replaces a synthesized `.keychain(errSecMissingEntitlement)`; the read never even ran, so a
    /// synthesized OSStatus was a lying error. Fail-loud + no-mint, unchanged; deliberately NOT
    /// matched by `isSoftwareFallbackError` -- a tombstone block must stay fail-loud, never a
    /// fallback mint.
    case migratedElsewhere
}

/// Fable-review FIX D: same remedy as `KeychainMasterKeyStore.KeyError.migratedElsewhere` (both map
/// from the same `KeychainEngineError.tombstoned`), so `NSApp.presentError` shows the truthful
/// signing/entitlement fact instead of a raw enum name. Metadata only: fixed string, no dynamic values.
extension SecureEnclaveWrapError: LocalizedError {
    public var errorDescription: String? {
        guard case .migratedElsewhere = self else { return nil }
        return "History was moved to protected storage by a signed install. Run the signed CopyNest app."
    }
}

/// Production SE wrapper. Permanent P-256 key in the enclave (`.privateKeyUsage` ONLY, no
/// biometric, decision 2), ECIES wrap/unwrap (decision 1, probe-proven: 32 -> 113 bytes, exact
/// round-trip). The private key material never leaves the enclave; only a token ref persists.
public struct SecureEnclaveKeyWrap: KeyWrapping {
    private let applicationTag: Data
    private static let algorithm: SecKeyAlgorithm = .eciesEncryptionCofactorVariableIVX963SHA256AESGCM

    public init(tag: String = "ai.copynest.enclave.masterwrap") {
        self.applicationTag = Data(tag.utf8)
    }

    public func wrap(_ keyMaterial: Data) throws -> Data {
        let priv = try loadOrCreateSEKey()
        guard let pub = SecKeyCopyPublicKey(priv) else { throw SecureEnclaveWrapError.noPublicKey }
        guard SecKeyIsAlgorithmSupported(pub, .encrypt, Self.algorithm) else {
            throw SecureEnclaveWrapError.algorithmUnsupported
        }
        var err: Unmanaged<CFError>?
        guard let blob = SecKeyCreateEncryptedData(pub, Self.algorithm, keyMaterial as CFData, &err) as Data? else {
            throw SecureEnclaveWrapError.wrapFailed(err?.takeRetainedValue())
        }
        return blob   // 113 bytes for a 32-byte input (probe-confirmed)
    }

    public func unwrap(_ wrapped: Data) throws -> Data {
        guard let priv = try lookupSEKey() else { throw SecureEnclaveWrapError.keyMissing }
        guard SecKeyIsAlgorithmSupported(priv, .decrypt, Self.algorithm) else {
            throw SecureEnclaveWrapError.algorithmUnsupported
        }
        var err: Unmanaged<CFError>?
        guard let raw = SecKeyCreateDecryptedData(priv, Self.algorithm, wrapped as CFData, &err) as Data? else {
            throw SecureEnclaveWrapError.unwrapFailed(err?.takeRetainedValue())
        }
        return raw
    }

    // MARK: - permanent SE key lifecycle

    private func loadOrCreateSEKey() throws -> SecKey {
        if let existing = try lookupSEKey() { return existing }
        return try createSEKey()
    }

    private func createSEKey() throws -> SecKey {
        var acErr: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,  // device-unlock gate; never leaves device
            .privateKeyUsage,                              // decision 2: NO biometric / no .userPresence
            &acErr) else { throw SecureEnclaveWrapError.accessControl(acErr?.takeRetainedValue()) }

        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: true,           // decision 3, needs real signing (probe: -34018 otherwise)
                kSecAttrApplicationTag as String: applicationTag,
                kSecAttrAccessControl as String: access
            ]
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err) else {
            throw SecureEnclaveWrapError.keyCreateFailed(err?.takeRetainedValue())  // -34018 in an unsigned/ad-hoc binary
        }
        return key
    }

    private func lookupSEKey() throws -> SecKey? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrApplicationTag as String: applicationTag,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecReturnRef as String: true
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let item else { throw SecureEnclaveWrapError.keychain(status) }
        return (item as! SecKey)
    }
}

/// Availability probe (decision 4): try a TRANSIENT SE key (`isPermanent: false`, the probe path
/// that works WITHOUT entitlement, so this never trips `-34018` on a capable machine) and confirm
/// ECIES is supported. Returns false on non-SE hardware (no `setoken`) → software fallback.
public enum SecureEnclaveProbe {
    public static func isAvailable() -> Bool {
        var acErr: Unmanaged<CFError>?
        guard let access = SecAccessControlCreateWithFlags(
            kCFAllocatorDefault, kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .privateKeyUsage, &acErr) else { return false }
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: false,   // transient, no persistence, no entitlement needed
                kSecAttrAccessControl as String: access
            ]
        ]
        var err: Unmanaged<CFError>?
        guard let key = SecKeyCreateRandomKey(attrs as CFDictionary, &err),
              let pub = SecKeyCopyPublicKey(key) else { return false }
        return SecKeyIsAlgorithmSupported(pub, .encrypt, .eciesEncryptionCofactorVariableIVX963SHA256AESGCM)
    }
}
#endif
