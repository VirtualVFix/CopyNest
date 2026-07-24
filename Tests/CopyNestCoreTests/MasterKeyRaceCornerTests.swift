// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 coverage (thin spot 5): duplicate-item reconciliation arms the section-B spec did not exercise:
// the SE store's own FRESH wrapped-add collision (not only the raw-migration collision), and the
// dangerous corner where the collision winner is itself corrupt — the re-fetch returns an unparseable
// record, which must fail loud rather than mint a SECOND key over the just-committed winner.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyRaceCornerTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var wrappedCoords: ItemCoordinates!
    private var rawCoords: ItemCoordinates!
    private let bothDomains = MasterKeyFixture.bothDomains

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        let suffix = UUID().uuidString
        wrappedCoords = ItemCoordinates(service: "ai.copynest.test.wrapped.\(suffix)", account: "primary")
        rawCoords = ItemCoordinates(service: "ai.copynest.test.raw.\(suffix)", account: "primary")
    }

    private func softwareStore() -> KeychainMasterKeyStore {
        KeychainMasterKeyStore(client: client, coordinates: rawCoords)
    }

    private func seStore(wrap: KeyWrapping = FakeKeyWrap()) -> SecureEnclaveMasterKeyStore {
        SecureEnclaveMasterKeyStore(client: client, wrap: wrap,
                                    wrappedCoordinates: wrappedCoords, rawCoordinates: rawCoords)
    }

    // MARK: - the SE store's FRESH wrapped-add collision converges on the committed winner.

    func testSEFreshWrappedCreateDuplicateRefetchesWinner() throws {
        // No raw item to migrate: this is the fresh createFirstKey path. A concurrent racer commits its
        // wrapped blob first, so this racer's add collides and must return the winner, discarding its own.
        let winnerBlob = try FakeKeyWrap().wrap(MasterKeyFixture.winnerKeyBytes)
        let winner = KeyItemRecord(value: winnerBlob, generic: MasterKeyFixture.winnerKeyIDGeneric)
        for d in bothDomains { client.scriptAddCollision(winner: winner, wrappedCoords, domain: d) }

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.winnerKeyBytes,
                       "the fresh racer converges on the committed winner's key, not its own minted key")
        XCTAssertEqual(keyID, MasterKeyFixture.winnerKeyID)
    }

    // MARK: - collision winner is corrupt: fail loud, never mint a second key over it. SECURITY PIN.

    func testSoftwareDuplicateWinnerUnparseableFailsLoudWithoutSecondMint() {
        // The add collides, and the re-fetched winner has an unparseable keyID. The store must surface
        // corruptItem, never loop into a second mint over the committed (if corrupt) winner.
        let corruptWinner = KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data([0x00, 0x01, 0x02]))
        client.scriptAddCollision(winner: corruptWinner, rawCoords, domain: .dataProtection)

        XCTAssertThrowsError(try softwareStore().loadOrCreate()) { error in
            guard case KeychainMasterKeyStore.KeyError.corruptItem(let corruption) = error else {
                return XCTFail("expected corruptItem, got \(type(of: error))")
            }
            XCTAssertEqual(corruption, .unparseableKeyID)
        }
        XCTAssertEqual(client.ops(.add).count, 1, "exactly one add attempt; a corrupt winner must not trigger a second mint")
    }

    func testSEDuplicateWinnerMissingKeyIDFailsLoudWithoutSecondMint() {
        // Same corner on the SE store's wrapped-add: a collision winner missing its keyID attribute must
        // surface corruptItem, not fall back to a software mint (corruptItem is not a fallback error).
        let corruptWinner = KeyItemRecord(value: try! FakeKeyWrap().wrap(MasterKeyFixture.keyBytes), generic: Data())
        client.scriptAddCollision(winner: corruptWinner, wrappedCoords, domain: .dataProtection)

        XCTAssertThrowsError(try seStore().loadOrCreate()) { error in
            guard case SecureEnclaveWrapError.corruptItem(let corruption) = error else {
                return XCTFail("expected corruptItem, got \(type(of: error))")
            }
            XCTAssertEqual(corruption, .missingKeyID)
        }
        XCTAssertNil(client.peekAny(rawCoords), "a corrupt wrapped winner must not route to a software raw mint")
        XCTAssertEqual(client.ops(.add).count, 1, "exactly one add attempt; no second mint over the corrupt winner")
    }
}
#endif
