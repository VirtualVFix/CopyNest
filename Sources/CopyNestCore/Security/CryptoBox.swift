import Foundation
import CryptoKit

public struct CryptoBox: CryptoBoxing {
    private let key: SymmetricKey
    private let keyID: UUID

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
