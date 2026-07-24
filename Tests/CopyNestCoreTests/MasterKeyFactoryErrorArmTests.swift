// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 coverage (thin spot 4): the factory's presence-check ERROR arms, resolved per domain and per
// coordinate, plus "a corrupt item counts as committed in EITHER domain" and "the probe is consulted on
// the genuinely-both-absent cell ONLY". The security through-line: an indeterminate or DP-unreachable
// read is never absence, so a probe can never outvote committed (or unreadable-but-committed) state.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyFactoryErrorArmTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var wrappedCoords: ItemCoordinates!
    private var rawCoords: ItemCoordinates!

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        wrappedCoords = MasterKeyStoreFactory.wrappedCoordinates
        rawCoords = MasterKeyStoreFactory.rawCoordinates
    }

    /// The same production helper `KeychainItemEngine` uses, reached here via `@testable import`.
    private func tombstone(for coords: ItemCoordinates) -> ItemCoordinates {
        tombstoneCoordinates(for: coords)
    }

    private func make(_ probe: ProbeSpy) -> MasterKeyStoring {
        MasterKeyStoreFactory.make(client: client, probe: probe.probe, wrap: FakeKeyWrap())
    }

    // MARK: - per-domain error arms route to the SE store, WITHOUT consulting the probe.

    func testWrappedDPNonEntitlementErrorRoutesToSEStoreNoProbe() {
        client.overridePresence(.error(errSecInteractionNotAllowed), wrappedCoords, domain: .dataProtection)
        let probe = ProbeSpy(returning: false)
        XCTAssertTrue(make(probe) is SecureEnclaveMasterKeyStore, "an indeterminate DP read is not absence")
        XCTAssertEqual(probe.callCount, 0, "an error arm must not consult the probe")
    }

    func testWrappedDPAbsentLegacyErrorRoutesToSEStoreNoProbe() {
        // DP says absent, but the legacy-file read faults: still indeterminate, still not a fresh install.
        client.overridePresence(.error(errSecInteractionNotAllowed), wrappedCoords, domain: .legacyFile)
        let probe = ProbeSpy(returning: false)
        XCTAssertTrue(make(probe) is SecureEnclaveMasterKeyStore)
        XCTAssertEqual(probe.callCount, 0)
    }

    func testRawCoordinateErrorArmRoutesToSEStoreNoProbe() {
        // Wrapped genuinely absent everywhere, but the RAW presence check faults: the error is on the raw
        // coordinate, and it must still route to the fail-loud store, not be read as a fresh install.
        client.overridePresence(.error(errSecInteractionNotAllowed), rawCoords, domain: .dataProtection)
        let probe = ProbeSpy(returning: false)
        XCTAssertTrue(make(probe) is SecureEnclaveMasterKeyStore)
        XCTAssertEqual(probe.callCount, 0)
    }

    // MARK: - DP-unreachable (-34018) is classified, not treated as a generic error.

    func testDPUnreachablePlusTombstoneCountsAsCommittedNoProbe() {
        client.overridePresence(.error(errSecMissingEntitlement), wrappedCoords, domain: .dataProtection)
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyIDGeneric, generic: Data()),
                    tombstone(for: wrappedCoords), domain: .legacyFile)
        let probe = ProbeSpy(returning: false)
        XCTAssertTrue(make(probe) is SecureEnclaveMasterKeyStore, "DP unreachable + tombstone = committed state")
        XCTAssertEqual(probe.callCount, 0, "committed-via-tombstone must not consult the probe")
    }

    // MARK: - .absent-shaped twin of the test above (fix-20 audit MAJOR 1). SECURITY PIN.

    func testDPAbsentPlusTombstoneCountsAsCommittedNoProbe() {
        // Empirically an unsigned process's DP presence read returns errSecItemNotFound (-25300) ->
        // `.absent`, NOT `.error(errSecMissingEntitlement)` -- only a DP ADD returns -34018. No override
        // is scripted on the DP coordinate: the fake's un-seeded default IS `.absent`, matching the real
        // read. `combinedPresence` must still treat a tombstoned item as committed on that shape.
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyIDGeneric, generic: Data()),
                    tombstone(for: wrappedCoords), domain: .legacyFile)
        let probe = ProbeSpy(returning: false)
        XCTAssertTrue(make(probe) is SecureEnclaveMasterKeyStore, "DP absent + tombstone = committed state")
        XCTAssertEqual(probe.callCount, 0, "committed-via-tombstone must not consult the probe")
    }

    func testDPUnreachableNoTombstoneButLegacyPresentCountsAsCommitted() {
        client.overridePresence(.error(errSecMissingEntitlement), wrappedCoords, domain: .dataProtection)
        client.seed(KeyItemRecord(value: try! FakeKeyWrap().wrap(MasterKeyFixture.keyBytes),
                                  generic: MasterKeyFixture.keyIDGeneric), wrappedCoords, domain: .legacyFile)
        let probe = ProbeSpy(returning: false)
        XCTAssertTrue(make(probe) is SecureEnclaveMasterKeyStore)
        XCTAssertEqual(probe.callCount, 0)
    }

    func testDPUnreachableNoTombstoneEmptyLegacyIsGenuinelyFreshAndConsultsProbe() {
        // The unsigned fresh machine: DP unreachable on BOTH coordinates, no tombstone, legacy empty ->
        // genuinely fresh, so the probe is the sole decision input (finding 1 cannot fire: nothing exists).
        client.overridePresence(.error(errSecMissingEntitlement), wrappedCoords, domain: .dataProtection)
        client.overridePresence(.error(errSecMissingEntitlement), rawCoords, domain: .dataProtection)
        let probe = ProbeSpy(returning: true)
        XCTAssertTrue(make(probe) is SecureEnclaveMasterKeyStore)
        XCTAssertEqual(probe.callCount, 1, "the genuinely-fresh cell consults the probe exactly once")
    }

    // MARK: - a corrupt item counts as committed in EITHER domain (presence never parses).

    func testCorruptRawInLegacyRoutesToSEStoreAndSurfacesCorruptItem() {
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data()), rawCoords, domain: .legacyFile)
        let store = make(ProbeSpy(returning: false))
        XCTAssertTrue(store is SecureEnclaveMasterKeyStore, "a corrupt raw item counts as committed, not fresh")
        XCTAssertThrowsError(try store.loadOrCreate()) { error in
            guard case SecureEnclaveWrapError.corruptItem = error else {
                return XCTFail("expected corruptItem, got \(type(of: error))")
            }
        }
        XCTAssertTrue(client.addedServices.isEmpty, "no fresh key minted over the corrupt raw item")
    }

    func testCorruptWrappedInDataProtectionRoutesToSEStoreAndSurfacesCorruptItem() {
        client.seed(KeyItemRecord(value: Data(), generic: MasterKeyFixture.keyIDGeneric), wrappedCoords, domain: .dataProtection)
        let store = make(ProbeSpy(returning: false))
        XCTAssertTrue(store is SecureEnclaveMasterKeyStore)
        XCTAssertThrowsError(try store.loadOrCreate()) { error in
            guard case SecureEnclaveWrapError.corruptItem(let corruption) = error else {
                return XCTFail("expected corruptItem, got \(type(of: error))")
            }
            XCTAssertEqual(corruption, .missingValueData)
        }
        XCTAssertTrue(client.addedServices.isEmpty)
    }

    // MARK: - both-present across domains: the factory routes to SE, resolution keeps DP authoritative.

    func testWrappedPresentInBothDomainsFactoryPicksDPAuthoritative() throws {
        let record = KeyItemRecord(value: try FakeKeyWrap().wrap(MasterKeyFixture.keyBytes),
                                   generic: MasterKeyFixture.keyIDGeneric)
        client.seed(record, wrappedCoords, domain: .dataProtection)
        client.seed(record, wrappedCoords, domain: .legacyFile)
        let probe = ProbeSpy(returning: false)

        let store = make(probe)
        XCTAssertTrue(store is SecureEnclaveMasterKeyStore)
        XCTAssertEqual(probe.callCount, 0)

        let (key, keyID) = try store.loadOrCreate()
        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "DP wins")
        XCTAssertNil(client.peek(wrappedCoords, domain: .legacyFile), "the legacy twin is cleaned up, DP is authoritative")
    }
}
#endif
