// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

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

    func testMACIsDeterministicSoDedupeHolds() {
        let box = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let data = Data("dedupe me".utf8)
        XCTAssertEqual(box.mac(data), box.mac(data))
    }

    func testMACIsKeyedSoItCannotBeRecomputedWithoutTheKey() {
        let data = Data("a guessable value".utf8)
        let a = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let b = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        // Different master keys must not collide — otherwise the fingerprint would be
        // recomputable by anyone hashing a guess (the confirmation attack this closes).
        XCTAssertNotEqual(a.mac(data), b.mac(data))
    }
}
