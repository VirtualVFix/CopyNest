// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 coverage (thin spots 2 + 3): the tombstone written on the DIRECT DP-create path (not only the
// legacy-migration path), and per-step failure injection into the add -> verify -> delete-last migration.
// Every failure arm's invariant: nothing is deleted, the legacy copy stays authoritative, the key still
// loads, and a later launch either retries or converges on DP. Driven through the two-domain fake client.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyMigrationFailureTests: XCTestCase {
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

    /// The same production helper `KeychainItemEngine` uses, reached here via `@testable import`.
    private func tombstone(for coords: ItemCoordinates) -> ItemCoordinates {
        tombstoneCoordinates(for: coords)
    }

    private func wrappedRecord() throws -> KeyItemRecord { try MasterKeyFixture.wrappedRecord() }

    // MARK: - spot 2: the tombstone is written on the DIRECT DP-create path, not only on migration.

    func testFreshCreateWritesTombstoneCarryingKeyIDStringOnly() throws {
        // A signed fresh install: the item is born in DP. Even with no legacy item to migrate, the
        // create path must lay the tombstone, or a later unsigned run sees "DP unreachable, nothing here".
        let (_, keyID) = try seStore().loadOrCreate()

        let tomb = try XCTUnwrap(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile),
                                 "a fresh DP create must lay a tombstone")
        XCTAssertEqual(tomb.value, Data(keyID.uuidString.utf8), "the tombstone value is the keyID string, metadata only")
        XCTAssertTrue(tomb.generic.isEmpty, "the tombstone carries no keyID attribute, only the string value")
        XCTAssertNil(client.peek(wrappedCoords, domain: .legacyFile), "no key bytes are written to the legacy domain")
    }

    func testFreshSignedInstallThenUnsignedRunFailsLoudOnTombstone() throws {
        // Fresh signed install lays the wrapped item in DP plus the tombstone via the direct-create path.
        _ = try seStore().loadOrCreate()
        XCTAssertNotNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile))
        let addsBefore = client.ops(.add).count

        // The SAME machine now runs an unsigned binary: every DP access returns -34018. The tombstone
        // proves committed state this process cannot read, so it must fail loud, never mint.
        client.overridePresence(.error(errSecMissingEntitlement), wrappedCoords, domain: .dataProtection)
        client.scriptFetchStatus(errSecMissingEntitlement, wrappedCoords, domain: .dataProtection)

        XCTAssertThrowsError(try seStore().loadOrCreate(),
                             "an unsigned run over a fresh DP-created install must fail loud on its tombstone")
        XCTAssertNil(client.peekAny(rawCoords), "the unsigned run mints no software key over the DP item")
        XCTAssertEqual(client.ops(.add).count, addsBefore, "no new item is added on the failed unsigned run")
    }

    // MARK: - .absent-shaped twin of the test above (fix-20 audit MAJOR 1). SECURITY PIN.

    func testFreshSignedInstallThenUnsignedRunFailsLoudOnTombstoneWhenDPReportsAbsent() throws {
        // Fresh signed install lays the wrapped item in DP plus the tombstone via the direct-create path.
        _ = try seStore().loadOrCreate()
        XCTAssertNotNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile))
        let addsBefore = client.ops(.add).count

        // The SAME machine now runs an unsigned binary. Empirically an unsigned DP READ returns
        // errSecItemNotFound (-25300), which the real client maps to `.absent` -- NOT
        // `.error(errSecMissingEntitlement)`; only DP ADDs return -34018. Since `resolve()`'s `.absent`
        // arm never even calls fetch, no fetch status needs scripting -- presence alone drives this.
        client.overridePresence(.absent, wrappedCoords, domain: .dataProtection)

        // fix-21 test 21 flip: the .absent tombstone path (`failIfTombstoned`) synthesizes
        // errSecMissingEntitlement today; green routes it to the dedicated tombstone case. Fail-loud +
        // no-mint stay TRUE; only the error shape changes.
        XCTAssertThrowsError(try seStore().loadOrCreate(),
                             "an unsigned run over a fresh DP-created install must fail loud even when DP reports .absent") { error in
            if case SecureEnclaveWrapError.keychain(errSecMissingEntitlement) = error {
                XCTFail("tombstone block threw synthesized keychain(errSecMissingEntitlement); a tombstone is not an OS status")
            }
            guard case SecureEnclaveWrapError.migratedElsewhere = error else {
                return XCTFail("expected SecureEnclaveWrapError.migratedElsewhere, got \(error)")
            }
        }
        XCTAssertNil(client.peekAny(rawCoords), "the unsigned run mints no software key over the DP item")
        XCTAssertEqual(client.ops(.add).count, addsBefore, "no new item is added on the failed unsigned run")
    }

    // MARK: - spot 3: migration step failures.

    // Step 1 (DP add) fails with a NON-entitlement status -> stay on legacy, delete nothing, retry later.
    func testDPAddNonEntitlementFailureStaysOnLegacyAndDeletesNothing() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        client.scriptAddStatus(errSecInteractionNotAllowed, wrappedCoords, domain: .dataProtection)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "the legacy key still loads")
        XCTAssertEqual(client.peek(wrappedCoords, domain: .legacyFile), legacy, "the legacy item is untouched")
        XCTAssertTrue(client.ops(.delete).isEmpty, "a failed DP add deletes nothing")
        XCTAssertNil(client.peek(wrappedCoords, domain: .dataProtection), "nothing lands in DP on a failed add")
        XCTAssertNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile), "no tombstone without a completed migration")
    }

    // Step 2 (verify) mismatches on the keyID ATTRIBUTE (not the value) -> best-effort DP cleanup, legacy kept.
    func testVerifyKeyIDAttrMismatchDeletesDPAndKeepsLegacy() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        // Same wrapped value, but the DP read-back reports a DIFFERENT keyID attribute: still a mismatch.
        let divergentKeyID = KeyItemRecord(value: legacy.value, generic: MasterKeyFixture.winnerKeyIDGeneric)
        client.scriptFetchReturns(divergentKeyID, wrappedCoords, domain: .dataProtection)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID, "the loaded legacy keyID is returned, not the divergent one")
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        XCTAssertEqual(client.peek(wrappedCoords, domain: .legacyFile), legacy, "legacy stays authoritative")
        XCTAssertNil(client.peek(wrappedCoords, domain: .dataProtection), "the divergent DP twin is cleaned up")
        XCTAssertNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile), "no tombstone on a mismatched verify")
    }

    // Step 2 (verify) read-back returns NIL (item vanished) -> treated as mismatch, legacy kept.
    func testVerifyReadBackNilDeletesDPAndKeepsLegacy() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        client.scriptFetchReturns(nil, wrappedCoords, domain: .dataProtection)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        XCTAssertEqual(client.peek(wrappedCoords, domain: .legacyFile), legacy, "a vanished read-back keeps legacy authoritative")
        XCTAssertNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile))
    }

    // Step 2 (verify) read-back THROWS -> `try?` swallows to nil, same conservative outcome as a mismatch.
    func testVerifyReadBackThrowsDeletesNothingDestructiveAndKeepsLegacy() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        client.scriptFetchStatus(errSecInteractionNotAllowed, wrappedCoords, domain: .dataProtection)

        let (key, keyID) = try seStore().loadOrCreate()

        XCTAssertEqual(keyID, MasterKeyFixture.keyID)
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "the legacy key survives a throwing verify")
        XCTAssertEqual(client.peek(wrappedCoords, domain: .legacyFile), legacy, "the legacy item is never deleted on a throwing verify")
    }

    // Step 3 (legacy delete) fails AFTER a passing verify -> both domains hold the item + tombstone; the
    // next launch prefers DP and completes the legacy delete idempotently (the rollback story's last row).
    func testLegacyDeleteFailureAfterVerifyLeavesBothDomainsThenConverges() throws {
        let legacy = try wrappedRecord()
        client.seed(legacy, wrappedCoords, domain: .legacyFile)
        client.scriptDeleteStatus(errSecInteractionNotAllowed, wrappedCoords, domain: .legacyFile)

        let (key1, keyID1) = try seStore().loadOrCreate()
        XCTAssertEqual(keyID1, MasterKeyFixture.keyID)
        XCTAssertEqual(key1.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        // The last step failed: DP has the copy, legacy still holds it, and the tombstone is written.
        XCTAssertEqual(client.peek(wrappedCoords, domain: .dataProtection), legacy, "DP holds the verified copy")
        XCTAssertEqual(client.peek(wrappedCoords, domain: .legacyFile), legacy, "the failed delete left the legacy copy")
        XCTAssertNotNil(client.peek(tombstone(for: wrappedCoords), domain: .legacyFile), "the tombstone is still written")

        // Follow-on launch: DP is authoritative, and the leftover legacy copy's delete now completes.
        let (key2, keyID2) = try seStore().loadOrCreate()
        XCTAssertEqual(keyID2, MasterKeyFixture.keyID, "DP wins on the next launch")
        XCTAssertEqual(key2.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes)
        XCTAssertNil(client.peek(wrappedCoords, domain: .legacyFile), "the leftover legacy copy is cleaned up idempotently")
    }
}
#endif
