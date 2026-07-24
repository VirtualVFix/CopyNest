// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 section A: the factory's committed-state precedence table, one test per cell, plus the
// section E guard predicate. Driven through FakeKeychainItemClient + a ProbeSpy so every cell is
// deterministic. References the not-yet-built section A/E API (see FakeKeychainItemClient.swift):
// this file compiles only once the green step lands `make(client:probe:wrap:)`, the factory
// coordinates, the client-injecting store inits, and `KeychainGuard`. Until then the compile failure
// is the recorded red.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyStoreFactoryPrecedenceTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var wrappedCoords: ItemCoordinates!
    private var rawCoords: ItemCoordinates!

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        wrappedCoords = MasterKeyStoreFactory.wrappedCoordinates
        rawCoords = MasterKeyStoreFactory.rawCoordinates
    }

    // A committed wrapped item that unwraps (via FakeKeyWrap) to the fixture master key.
    private func seedWrapped(_ domain: KeychainDomain = .legacyFile) throws {
        let blob = try FakeKeyWrap().wrap(MasterKeyFixture.keyBytes)
        client.seed(KeyItemRecord(value: blob, generic: MasterKeyFixture.keyIDGeneric), wrappedCoords, domain: domain)
    }

    // A committed raw software item holding the fixture master key.
    private func seedRaw(_ domain: KeychainDomain = .legacyFile) {
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                    rawCoords, domain: domain)
    }

    private func make(probe: ProbeSpy, wrap: KeyWrapping = FakeKeyWrap()) -> MasterKeyStoring {
        MasterKeyStoreFactory.make(client: client, probe: probe.probe, wrap: wrap)
    }

    private func addsOnRawCoords() -> Bool {
        client.ops(.add).contains { $0.service == rawCoords.service }
    }

    // MARK: - 1. wrapped present + probe false -> SE store (finding 1). SECURITY PIN.

    func testWrappedPresentProbeFalseSelectsSEStore() throws {
        try seedWrapped()
        let probe = ProbeSpy(returning: false)
        XCTAssertTrue(make(probe: probe) is SecureEnclaveMasterKeyStore,
                      "a committed wrapped blob must outrank a false capability probe")
    }

    // MARK: - 2. the orphaning scenario itself: unwrap the committed key, never mint. SECURITY PIN.

    func testWrappedPresentProbeFalseUnwrapsWithoutMinting() throws {
        try seedWrapped()
        let probe = ProbeSpy(returning: false)
        let (key, keyID) = try make(probe: probe).loadOrCreate()

        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertFalse(addsOnRawCoords(), "a probe blip must not mint a fresh raw key over committed history")
    }

    // MARK: - 3. both present (crash-interrupted feature-11 migration): W authoritative, raw cleaned.

    func testBothPresentSelectsSEStoreUnwrapsWrappedAndCleansRaw() throws {
        try seedWrapped()
        seedRaw()
        let probe = ProbeSpy(returning: false)
        let store = make(probe: probe)
        XCTAssertTrue(store is SecureEnclaveMasterKeyStore)

        let (key, keyID) = try store.loadOrCreate()
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertNil(client.peekAny(rawCoords), "the interrupted migration's raw item is cleaned up on the steady-state path")
    }

    // MARK: - 4. raw only -> SE store migrates preserving keyID.

    func testRawOnlySelectsSEStoreAndMigratesPreservingKeyID() throws {
        seedRaw()
        let probe = ProbeSpy(returning: false)
        let store = make(probe: probe)
        XCTAssertTrue(store is SecureEnclaveMasterKeyStore, "the raw-only cell is owned by the SE store's migration arm")

        let (key, keyID) = try store.loadOrCreate()
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        XCTAssertEqual(keyID, MasterKeyFixture.keyID, "migration preserves the keyID byte-for-byte")
        XCTAssertNotNil(client.peekAny(wrappedCoords), "the raw key was lifted into a wrapped item")
    }

    // MARK: - 5. raw only + wrap unimplemented -> software fallback loads raw, migrates nothing.

    func testRawOnlyWithUnimplementedWrapLoadsRawViaSoftwareFallback() throws {
        seedRaw()
        let probe = ProbeSpy(returning: false)
        let store = make(probe: probe, wrap: FailingKeyWrap(status: errSecUnimplemented))

        let (key, keyID) = try store.loadOrCreate()
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertNil(client.peekAny(wrappedCoords), "no wrap is possible, so nothing is migrated")
        XCTAssertNotNil(client.peekAny(rawCoords), "the raw item is left in place, never deleted")
    }

    // MARK: - 6. the probe is consulted only in the both-absent cell. SECURITY PIN.

    func testProbeConsultedOnlyWhenBothAbsent() throws {
        // Cells 1-5: a committed item exists, the probe must never be called.
        let wrappedProbe = ProbeSpy(returning: false)
        try seedWrapped()
        _ = make(probe: wrappedProbe)
        XCTAssertEqual(wrappedProbe.callCount, 0, "committed state must decide without consulting the probe")

        client = FakeKeychainItemClient()
        let rawProbe = ProbeSpy(returning: false)
        seedRaw()
        _ = make(probe: rawProbe)
        XCTAssertEqual(rawProbe.callCount, 0)

        // The genuinely fresh cell: the probe is the sole remaining decision input.
        client = FakeKeychainItemClient()
        let freshProbe = ProbeSpy(returning: true)
        _ = make(probe: freshProbe)
        XCTAssertEqual(freshProbe.callCount, 1, "only a fresh install consults the probe")
    }

    // MARK: - 7. fresh install: probe true creates wrapped, probe false creates raw.

    func testFreshInstallProbeTrueCreatesWrappedProbeFalseCreatesRaw() throws {
        let trueProbe = ProbeSpy(returning: true)
        let seStore = make(probe: trueProbe)
        XCTAssertTrue(seStore is SecureEnclaveMasterKeyStore)
        let created = try seStore.loadOrCreate()
        XCTAssertEqual(created.key.bitCount, 256)
        XCTAssertNotNil(client.peekAny(wrappedCoords))

        client = FakeKeychainItemClient()
        let falseProbe = ProbeSpy(returning: false)
        let swStore = make(probe: falseProbe)
        XCTAssertTrue(swStore is KeychainMasterKeyStore)
        let sw = try swStore.loadOrCreate()
        XCTAssertEqual(sw.key.bitCount, 256)
        XCTAssertNotNil(client.peekAny(rawCoords))
        XCTAssertNil(client.peekAny(wrappedCoords))
    }

    // MARK: - 8. indeterminate presence is NOT absence: fail loud, mint nothing. SECURITY PIN.

    func testIndeterminatePresenceFailsLoudAndNeverMints() {
        client.overridePresence(.error(errSecInteractionNotAllowed), wrappedCoords, domain: .legacyFile)
        client.overridePresence(.error(errSecInteractionNotAllowed), wrappedCoords, domain: .dataProtection)
        // A faulting presence read routes to the SE store, whose own read hits the same fault and throws.
        let probe = ProbeSpy(returning: false)
        let store = make(probe: probe)
        // Make the store's own read fault too, so the loud throw is guaranteed.
        client.scriptFetchStatus(errSecInteractionNotAllowed, wrappedCoords, domain: .dataProtection)
        client.scriptFetchStatus(errSecInteractionNotAllowed, wrappedCoords, domain: .legacyFile)

        XCTAssertThrowsError(try store.loadOrCreate(), "an indeterminate keychain read must never be treated as absent")
        XCTAssertTrue(client.addedServices.isEmpty, "nothing may be minted on an indeterminate read")
    }

    // MARK: - 9. presence checks never request item data (the factory never touches key bytes).

    func testPresenceChecksNeverRequestItemData() throws {
        try seedWrapped()
        _ = make(probe: ProbeSpy(returning: false))   // selection only, no loadOrCreate
        XCTAssertTrue(client.ops(.fetch).isEmpty, "selection uses presence()/metadata reads, never a data-returning fetch")
        XCTAssertFalse(client.ops(.presence).isEmpty, "selection did run presence checks")
    }

    // MARK: - 20. the forbidden-construction guard predicate (pure function).

    func testForbiddenConstructionPredicateCells() {
        let prodService = "ai.copynest.MasterKey"
        let prodAccount = "primary"
        let testService = "ai.copynest.test.raw.\(UUID().uuidString)"
        let xctestEnv = ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]
        let plainEnv: [String: String] = [:]   // `make run`: DEBUG but not XCTest

        // Production identifiers under XCTest -> forbidden.
        XCTAssertTrue(KeychainGuard.isForbiddenTestConstruction(
            service: prodService, account: prodAccount, environment: xctestEnv))
        // Test identifiers under XCTest -> allowed (only production coordinates are forbidden).
        XCTAssertFalse(KeychainGuard.isForbiddenTestConstruction(
            service: testService, account: prodAccount, environment: xctestEnv))
        // Production identifiers outside XCTest (`make run`) -> allowed.
        XCTAssertFalse(KeychainGuard.isForbiddenTestConstruction(
            service: prodService, account: prodAccount, environment: plainEnv))
    }
}
#endif
