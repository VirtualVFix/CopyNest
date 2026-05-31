// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import CryptoKit

public struct CryptoBox: CryptoBoxing {
    private let key: SymmetricKey
    public let keyID: UUID

    public init(key: SymmetricKey, keyID: UUID) {
        self.key = key
        self.keyID = keyID
    }

    public func seal(_ plaintext: Data, aad: Data) throws -> SealedPayload {
        let sealed = try AES.GCM.seal(plaintext, using: key, authenticating: aad)
        return SealedPayload(
            ciphertext: sealed.ciphertext,
            nonce: Data(sealed.nonce),
            tag: sealed.tag,
            keyID: keyID
        )
    }

    /// Keyed fingerprint for dedupe. Uses HMAC-SHA256 under a subkey derived from the
    /// master key, so the digest can't be recomputed (and clipboard values can't be
    /// confirmed) by anyone without the Keychain key. The subkey is separated from the
    /// AES-GCM encryption key via HKDF so the two never share key material.
    public func mac(_ data: Data) -> Data {
        let macKey = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: key,
            info: Data("CopyNest-dedupe-hmac".utf8),
            outputByteCount: 32
        )
        return Data(HMAC<SHA256>.authenticationCode(for: data, using: macKey))
    }

    public func open(_ payload: SealedPayload, aad: Data) throws -> Data {
        let nonce = try AES.GCM.Nonce(data: payload.nonce)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: payload.ciphertext, tag: payload.tag)
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }
}

public enum CryptoBoxError: Error {
    case keyNotInitialized
    case decryptionFailed
}
