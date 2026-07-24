// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 section B: race-safe first creation. `store()` / `storeWrapped()` become add-only (no
// unconditional delete); on `errSecDuplicateItem` they re-fetch and return the winner, discarding the
// loser's freshly minted key before anything is sealed under it; a duplicate that then vanishes fails
// loud. Driven through FakeKeychainItemClient (add-only semantics + a scripted concurrent collision).
// References the not-yet-built client-injecting store inits (section B/E), so the compile failure is
// the recorded red until the green step lands them.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyCreationRaceTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var rawCoords: ItemCoordinates!
    private var wrappedCoords: ItemCoordinates!
    private let bothDomains = MasterKeyFixture.bothDomains

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        let suffix = UUID().uuidString
        rawCoords = ItemCoordinates(service: "ai.copynest.test.raw.\(suffix)", account: "primary")
        wrappedCoords = ItemCoordinates(service: "ai.copynest.test.wrapped.\(suffix)", account: "primary")
    }

    private func softwareStore() -> KeychainMasterKeyStore {
        KeychainMasterKeyStore(client: client, coordinates: rawCoords)
    }

    private func seStore(wrap: KeyWrapping = FakeKeyWrap()) -> SecureEnclaveMasterKeyStore {
        SecureEnclaveMasterKeyStore(client: client, wrap: wrap,
                                    wrappedCoordinates: wrappedCoords, rawCoordinates: rawCoords)
    }

    // MARK: - 10. creation is add-only: no delete precedes the add, in either store.

    func testCreateIssuesAddWithoutDelete() throws {
        _ = try softwareStore().loadOrCreate()
        XCTAssertTrue(client.ops(.delete).isEmpty, "software fresh-create must be add-only, never delete-then-add")
        XCTAssertFalse(client.ops(.add).isEmpty)

        client = FakeKeychainItemClient()
        _ = try seStore().loadOrCreate()
        XCTAssertTrue(client.ops(.delete).isEmpty, "SE fresh-create must be add-only, never delete-then-add")
        XCTAssertFalse(client.ops(.add).isEmpty)
    }

    // MARK: - 11. software duplicate re-fetches the winner; the loser never seals. SECURITY PIN.

    func testSoftwareCreateDuplicateRefetchesWinner() throws {
        let winner = KeyItemRecord(value: MasterKeyFixture.winnerKeyBytes, generic: MasterKeyFixture.winnerKeyIDGeneric)
        for d in bothDomains { client.scriptAddCollision(winner: winner, rawCoords, domain: d) }

        let (key, keyID) = try softwareStore().loadOrCreate()

        // The winner's key/keyID came back, not the loser's freshly minted key.
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.winnerKeyBytes)
        XCTAssertEqual(keyID, MasterKeyFixture.winnerKeyID)
        // A payload sealed under the RETURNED key opens under the winner's key: no orphaning.
        let aad = Data("item-id|public.utf8-plain-text".utf8)
        let sealed = try CryptoBox(key: key, keyID: keyID).seal(Data("value".utf8), aad: aad)
        let opened = try CryptoBox(key: MasterKeyFixture.winnerKey, keyID: MasterKeyFixture.winnerKeyID)
            .open(sealed, aad: aad)
        XCTAssertEqual(opened, Data("value".utf8))
    }

    // MARK: - 12. two SE migrations race on the same raw key: the duplicate arm converges.

    func testSEWrappedDuplicateConverges() throws {
        // A shared legacy raw key both racers migrate from.
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                    rawCoords, domain: .legacyFile)
        // The winning racer already committed its wrapped blob (same raw key + keyID).
        let winnerBlob = try FakeKeyWrap().wrap(MasterKeyFixture.keyBytes)
        let winner = KeyItemRecord(value: winnerBlob, generic: MasterKeyFixture.keyIDGeneric)
        for d in bothDomains { client.scriptAddCollision(winner: winner, wrappedCoords, domain: d) }

        let (key, keyID) = try seStore().loadOrCreate()
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "both racers converge on the one committed key")
        XCTAssertEqual(keyID, MasterKeyFixture.keyID, "the keyID is identical whichever blob wins")
    }

    // MARK: - 13. duplicate then re-fetch nil fails loud: no loop, one add, never mints again.

    func testDuplicateThenMissingFailsLoud() {
        // The add reports a duplicate, but no winner is actually committed (a delete slipped in).
        for d in bothDomains { client.scriptAddStatus(errSecDuplicateItem, rawCoords, domain: d) }

        XCTAssertThrowsError(try softwareStore().loadOrCreate()) { error in
            guard case KeychainMasterKeyStore.KeyError.keychainFailure(let status) = error else {
                return XCTFail("expected keychainFailure, got \(type(of: error))")
            }
            XCTAssertEqual(status, errSecDuplicateItem)
        }
        XCTAssertEqual(client.ops(.add).count, 1, "exactly one mint attempt; the duplicate must not loop into a second add")
    }
}
#endif
