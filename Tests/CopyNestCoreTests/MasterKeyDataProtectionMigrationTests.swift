// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 section C: data-protection keychain adoption + lazy verified migration. Every seam-testable
// cell of the migration matrix, driven through FakeKeychainItemClient's two domains. The invariants:
// migration is add -> read-back verify -> delete-last (destructive step gated on proof); any failure
// deletes nothing; the tombstone carries the keyID STRING only; DP-unreachable + tombstone = fail loud
// (never mint), finding 1 sealed at the DP door; key material + keyID are byte-preserved end to end.
//
// References the not-yet-built section C behavior + client-injecting store inits (E). Compile failure
// is the recorded red until the green step lands them. Real securityd DP acceptance, real -34018
// shapes, and access-group defaults are fenced to the signed-app manual pass, not provable here.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyDataProtectionMigrationTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var wrappedCoords: ItemCoordinates!
    private var rawCoords: ItemCoordinates!

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        let suffix = UUID().uuidString
        wrappedCoords = ItemCoordinates(service: "ai.copynest.test.wrapped.\(suffix)", account: "primary")
        rawCoords = ItemCoordinates(service: "ai.copynest.test.raw.\(suffix)", account: "primary")
    }

    private func seStore(wrap: KeyWrapping = FakeKeyWrap()) -> SecureEnclaveMasterKeyStore {
        SecureEnclaveMasterKeyStore(client: client, wrap: wrap,
                                    wrappedCoordinates: wrappedCoords, rawCoordinates: rawCoords)
    }

    /// The companion legacy-file tombstone coordinate (`<service>.dpMigrated`) — the same production
    /// helper `KeychainItemEngine` uses, reached here via `@testable import`.
    private func tombstone(for coords: ItemCoordinates) -> ItemCoordinates {
        tombstoneCoordinates(for: coords)
    }

    private func wrappedRecord() throws -> KeyItemRecord { try MasterKeyFixture.wrappedRecord() }

    private func firstIndex(_ kind: FakeKeychainItemClient.OpKind, _ coords: ItemCoordinates,
                            _ domain: KeychainDomain) -> Int? {
        client.operations.firstIndex {
            $0.kind == kind && $0.service == coords.service && $0.domain == domain
        }
    }

    // MARK: - 21. signed fresh install writes the item into the DP domain, legacy empty.

    func testSignedFreshInstallWritesToDataProtectionDomain() throws {
        _ = try seStore().loadOrCreate()
        XCTAssertNotNil(client.peek(wrappedCoords, domain: .dataProtection), "a fresh item is born in the DP domain")
        XCTAssertNil(client.peek(wrappedCoords, domain: .legacyFile), "nothing is written to the legacy domain")
    }

    // MARK: - 22. migration order: DP add -> DP read-back -> legacy delete (delete gated on verify). SECURITY PIN.

    func testLegacyItemMigratesAddVerifyDeleteInOrder() throws {
        client.seed(try wrappedRecord(), wrappedCoords, domain: .legacyFile)

        _ = try seStore().loadOrCreate()

        let add = try XCTUnwrap(firstIndex(.add, wrappedCoords, .dataProtection), "expected a DP add")
        let verify = try XCTUnwrap(firstIndex(.fetch, wrappedCoords, .dataProtection), "expected a DP read-back verify")
        let delete = try XCTUnwrap(firstIndex(.delete, wrappedCoords, .legacyFile), "expected a legacy delete")
        XCTAssertLessThan(add, verify, "the read-back must follow the DP add")
        XCTAssertLessThan(verify, delete, "the destructive legacy delete must be gated on a passing verify, never precede it")
    }

    // MARK: - 23. migration preserves value + keyID bytes and keeps existing rows opening. SECURITY PIN.

    func testDPMigrationPreservesBytesAndKeyID() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        // A payload sealed under the pre-migration key + keyID.
        let aad = Data("item-id|public.utf8-plain-text".utf8)
        let sealed = try CryptoBox(key: MasterKeyFixture.key, keyID: MasterKeyFixture.keyID).seal(Data("value".utf8), aad: aad)

        let (key, keyID) = try seStore().loadOrCreate()

        let dp = try XCTUnwrap(client.peek(wrappedCoords, domain: .dataProtection))
        XCTAssertEqual(dp.value, legacy.value, "the wrapped blob is byte-identical across domains")
        XCTAssertEqual(dp.generic, legacy.generic, "the keyID bytes are byte-identical across domains")
        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(try CryptoBox(key: key, keyID: keyID).open(sealed, aad: aad), Data("value".utf8),
                       "key-material continuity: a row sealed before migration still opens after")
    }

    // MARK: - 24. tombstone carries the keyID string only; no key bytes leave the DP domain. SECURITY PIN.

    func testDPMigrationWritesTombstoneCarryingKeyIDOnly() throws {
        client.seed(try wrappedRecord(), wrappedCoords, domain: .legacyFile)

        _ = try seStore().loadOrCreate()

        let tomb = try XCTUnwrap(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile), "a tombstone is written")
        XCTAssertEqual(tomb.value, MasterKeyFixture.keyIDGeneric, "the tombstone value is the keyID string, metadata only")
        // Every add outside the DP domain targets only the tombstone coordinate — no key material rides legacy.
        let tombService = tombstone(for: wrappedCoords).service
        let nonDPKeyAdds = client.ops(.add).filter { $0.domain != .dataProtection && $0.service != tombService }
        XCTAssertTrue(nonDPKeyAdds.isEmpty, "no key bytes are ever written outside the DP domain")
    }

    // MARK: - 25. -34018 on the DP add: stay on legacy untouched, nothing deleted, nothing tombstoned.

    func testDPEntitlementErrorStaysOnLegacyUntouched() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        client.scriptAddStatus(errSecMissingEntitlement, wrappedCoords, domain: .dataProtection)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "the legacy key still loads")
        XCTAssertEqual(client.peek(wrappedCoords, domain: .legacyFile), legacy, "the legacy item is untouched")
        XCTAssertTrue(client.ops(.delete).isEmpty, "an unsigned process deletes nothing")
        XCTAssertNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile), "no tombstone without a completed migration")
    }

    // MARK: - 26. DP unreachable + tombstone present: fail loud, never mint (finding 1 at the DP door). SECURITY PIN.

    func testTombstonePresentAndDPUnreachableFailsLoud() {
        // A migrated machine: the tombstone proves a DP item exists, but this (unsigned) process
        // gets -34018 from every DP read and cannot see it.
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyIDGeneric, generic: MasterKeyFixture.keyIDGeneric),
                    tombstone(for: wrappedCoords), domain: .legacyFile)
        client.overridePresence(.error(errSecMissingEntitlement), wrappedCoords, domain: .dataProtection)
        client.scriptFetchStatus(errSecMissingEntitlement, wrappedCoords, domain: .dataProtection)

        XCTAssertThrowsError(try seStore().loadOrCreate(),
                             "committed state this process cannot read must fail loud, never mint")
        XCTAssertTrue(client.addedServices.isEmpty, "no fresh key minted on a migrated machine")
    }

    // MARK: - 26b. .absent-shaped twin of 26 (fix-20 audit MAJOR 1). SECURITY PIN.

    func testTombstonePresentAndDPAbsentFailsLoud() {
        // Empirically (probe binary, ad-hoc signed): an unsigned process's DP PRESENCE/FETCH calls
        // return errSecItemNotFound (-25300), which the real client maps to `.absent` -- NOT
        // `.error(errSecMissingEntitlement)`. Only a DP ADD returns -34018. So the shape a migrated-
        // then-unsigned-run actually sees is DP `.absent`, not `.error`; this is the same fail-loud pin
        // as 26 above but scripting nothing on the DP coordinate (the fake's un-seeded default IS
        // `.absent`, matching the real read).
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyIDGeneric, generic: MasterKeyFixture.keyIDGeneric),
                    tombstone(for: wrappedCoords), domain: .legacyFile)

        // fix-21 test 21 flip: the .absent tombstone path (`failIfTombstoned`) synthesizes
        // errSecMissingEntitlement today, a lying OSStatus (the read never even ran). Green routes it
        // to the dedicated tombstone case, mapped to SecureEnclaveWrapError.migratedElsewhere. The
        // fail-loud + no-mint pins below stay TRUE across the flip; only the error SHAPE changes.
        XCTAssertThrowsError(try seStore().loadOrCreate(),
                             "committed state this process cannot read must fail loud even when DP reports .absent") { error in
            // Runnable-red-safe half: no synthesized -34018 may ride the thrown error.
            if case SecureEnclaveWrapError.keychain(errSecMissingEntitlement) = error {
                XCTFail("tombstone block threw synthesized keychain(errSecMissingEntitlement); a tombstone is not an OS status")
            }
            // Compile-fail half (green adds the case): the tombstone throws its own dedicated error.
            guard case SecureEnclaveWrapError.migratedElsewhere = error else {
                return XCTFail("expected SecureEnclaveWrapError.migratedElsewhere, got \(error)")
            }
        }
        XCTAssertTrue(client.addedServices.isEmpty, "no fresh key minted on a migrated machine")
    }

    // MARK: - 27. unsigned fresh machine: -34018 on DP + no tombstone + empty legacy -> mint in legacy.

    func testUnsignedFreshMachineMintsInLegacy() throws {
        client.scriptAddStatus(errSecMissingEntitlement, wrappedCoords, domain: .dataProtection)

        let (key, _) = try seStore().loadOrCreate()

        XCTAssertEqual(key.bitCount, 256, "the dev loop still gets a working key")
        XCTAssertNotNil(client.peek(wrappedCoords, domain: .legacyFile), "the fresh key lands in the legacy domain")
        XCTAssertNil(client.peek(wrappedCoords, domain: .dataProtection))
    }

    // MARK: - 28. a divergent read-back deletes nothing and keeps the legacy key.

    func testVerifyMismatchDeletesNothingAndKeepsLegacyKey() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        // The DP read-back returns bytes that do not match what was added.
        let divergent = KeyItemRecord(value: Data(repeating: 0xEE, count: legacy.value.count), generic: legacy.generic)
        client.scriptFetchReturns(divergent, wrappedCoords, domain: .dataProtection)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "the loaded legacy key is returned")
        XCTAssertEqual(client.peek(wrappedCoords, domain: .legacyFile), legacy, "legacy stays authoritative")
        XCTAssertNil(client.peek(wrappedCoords, domain: .dataProtection), "the divergent DP twin is cleaned up, not kept")
    }

    // MARK: - 29. crash between DP add and legacy delete converges on the next load.

    func testCrashBetweenDPAddAndLegacyDeleteConvergesNextLoad() throws {
        let record = try wrappedRecord()
        client.seed(record, wrappedCoords, domain: .dataProtection)
        client.seed(record, wrappedCoords, domain: .legacyFile)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "DP wins")
        XCTAssertNil(client.peek(wrappedCoords, domain: .legacyFile), "the leftover legacy copy's delete completes idempotently")
        // fix-20 audit MEDIUM 2: the tombstone is repaired on the DP-present arm, closing the crash-
        // before-tombstone window (no tombstone was seeded here -- only the crash's two record copies).
        XCTAssertNotNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile),
                        "convergence repairs a missing tombstone, not just the leftover legacy copy")
    }

    // MARK: - 30. composite: legacy raw -> SE wrap -> DP wrapped, one launch, history intact. SECURITY PIN.

    func testCompositeRawToSEWrapToDPInOneLaunch() throws {
        // A pre-feature-11 install: a legacy RAW key, plus a payload sealed under it.
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                    rawCoords, domain: .legacyFile)
        let aad = Data("item-id|public.utf8-plain-text".utf8)
        let sealed = try CryptoBox(key: MasterKeyFixture.key, keyID: MasterKeyFixture.keyID).seal(Data("value".utf8), aad: aad)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertNotNil(client.peek(wrappedCoords, domain: .dataProtection), "the wrapped blob lands in DP")
        XCTAssertNil(client.peek(rawCoords, domain: .legacyFile), "the raw key is gone from legacy")
        XCTAssertNil(client.peek(rawCoords, domain: .dataProtection), "the raw key is nowhere")
        XCTAssertNotNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile), "a tombstone marks the DP migration")
        XCTAssertEqual(keyID, MasterKeyFixture.keyID, "keyID preserved through the whole composite path")
        XCTAssertEqual(try CryptoBox(key: key, keyID: keyID).open(sealed, aad: aad), Data("value".utf8),
                       "the pre-migration payload still opens: full-path key-material continuity")
    }

    // MARK: - 31. already migrated: read DP, issue no legacy-domain writes.

    func testAlreadyMigratedReadsDPWithNoLegacyWrites() throws {
        client.seed(try wrappedRecord(), wrappedCoords, domain: .dataProtection)
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyIDGeneric, generic: MasterKeyFixture.keyIDGeneric),
                    tombstone(for: wrappedCoords), domain: .legacyFile)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        let legacyWrites = client.operations.filter { ($0.kind == .add || $0.kind == .delete) && $0.domain == .legacyFile }
        XCTAssertTrue(legacyWrites.isEmpty, "steady state issues no legacy-domain writes")
    }
}
#endif
