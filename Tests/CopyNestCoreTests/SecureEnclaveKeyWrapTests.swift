// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

/// Proves the ECIES wrap/unwrap CRYPTO on real Secure-Enclave hardware, using a TRANSIENT SE key
/// (`isPermanent: false`) — the one SE path that works from an unsigned `swift test` binary (the
/// permanent key returns `-34018`, so it is the manual signed-app gate, never a unit test). Every case
/// is gated on `SecureEnclaveMasterKeyStore.isAvailable()` and SKIPS on non-SE CI rather than failing.
/// A transient key persists nothing, so these tests leave zero Keychain residue by construction.
final class SecureEnclaveKeyWrapTests: XCTestCase {
    private static let algorithm: SecKeyAlgorithm = .eciesEncryptionCofactorVariableIVX963SHA256AESGCM

    /// Mint a transient (non-persisted) Secure-Enclave P-256 key, `.privateKeyUsage` only — the probe
    /// path. Nothing is written to the Keychain, so there is nothing to clean up.
    private func makeTransientSEKey() throws -> SecKey {
        var acErr: Unmanaged<CFError>?
        let access = try XCTUnwrap(SecAccessControlCreateWithFlags(
            kCFAllocatorDefault,
            kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
            .privateKeyUsage,
            &acErr
        ))
        let attrs: [String: Any] = [
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecAttrKeySizeInBits as String: 256,
            kSecAttrTokenID as String: kSecAttrTokenIDSecureEnclave,
            kSecPrivateKeyAttrs as String: [
                kSecAttrIsPermanent as String: false,
                kSecAttrAccessControl as String: access
            ]
        ]
        var err: Unmanaged<CFError>?
        return try XCTUnwrap(SecKeyCreateRandomKey(attrs as CFDictionary, &err))
    }

    // MARK: - 1. transient-SE ECIES round-trip is exact

    func testTransientSEWrapUnwrapRoundTrips() throws {
        try XCTSkipUnless(SecureEnclaveMasterKeyStore.isAvailable(), "no Secure Enclave on this host")
        let priv = try makeTransientSEKey()
        let pub = try XCTUnwrap(SecKeyCopyPublicKey(priv))

        let masterKey = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var wrapErr: Unmanaged<CFError>?
        let wrapped = try XCTUnwrap(
            SecKeyCreateEncryptedData(pub, Self.algorithm, masterKey as CFData, &wrapErr) as Data?
        )
        XCTAssertNotEqual(wrapped, masterKey)  // it is real ciphertext, not the plaintext key

        var unwrapErr: Unmanaged<CFError>?
        let unwrapped = try XCTUnwrap(
            SecKeyCreateDecryptedData(priv, Self.algorithm, wrapped as CFData, &unwrapErr) as Data?
        )
        XCTAssertEqual(unwrapped, masterKey)  // exact round-trip on real SE hardware
    }

    // MARK: - 2. wrapped blob is the probe-confirmed size

    func testWrappedBlobIsExpectedSize() throws {
        try XCTSkipUnless(SecureEnclaveMasterKeyStore.isAvailable(), "no Secure Enclave on this host")
        let priv = try makeTransientSEKey()
        let pub = try XCTUnwrap(SecKeyCopyPublicKey(priv))

        let raw = SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
        var err: Unmanaged<CFError>?
        let wrapped = try XCTUnwrap(
            SecKeyCreateEncryptedData(pub, Self.algorithm, raw as CFData, &err) as Data?
        )
        // ECIES (ephemeral pubkey + variable IV + AES-GCM tag) over 32 bytes -> 113 bytes (probe).
        // A format/algorithm change would move this; pin it.
        XCTAssertEqual(wrapped.count, 113)
    }

    // MARK: - 3. the chosen ECIES algorithm is supported on this SE

    func testECIESAlgorithmSupportedOnThisSE() throws {
        try XCTSkipUnless(SecureEnclaveMasterKeyStore.isAvailable(), "no Secure Enclave on this host")
        let priv = try makeTransientSEKey()
        let pub = try XCTUnwrap(SecKeyCopyPublicKey(priv))
        XCTAssertTrue(SecKeyIsAlgorithmSupported(pub, .encrypt, Self.algorithm))
        XCTAssertTrue(SecKeyIsAlgorithmSupported(priv, .decrypt, Self.algorithm))
    }
}
#endif
