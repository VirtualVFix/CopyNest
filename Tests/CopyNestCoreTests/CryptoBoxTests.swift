import XCTest
import CryptoKit
@testable import CopyNestCore

final class CryptoBoxTests: XCTestCase {
    func testRoundTrip() throws {
        let key = SymmetricKey(size: .bits256)
        let box = CryptoBox(key: key, keyID: UUID())
        let plaintext = Data("the quick brown fox".utf8)
        let aad = Data("aad".utf8)
        let sealed = try box.seal(plaintext, aad: aad)
        let opened = try box.open(sealed, aad: aad)
        XCTAssertEqual(opened, plaintext)
    }

    func testWrongAADFailsOpen() throws {
        let key = SymmetricKey(size: .bits256)
        let box = CryptoBox(key: key, keyID: UUID())
        let sealed = try box.seal(Data("hi".utf8), aad: Data("aad1".utf8))
        XCTAssertThrowsError(try box.open(sealed, aad: Data("aad2".utf8)))
    }
}
