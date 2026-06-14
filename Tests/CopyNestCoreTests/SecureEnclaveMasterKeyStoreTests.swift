// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

/// Migration / fallback / store-logic suite for `SecureEnclaveMasterKeyStore`, driven entirely
/// through a fake `KeyWrapping` provider so no Secure Enclave (and no entitlement) is needed — the
/// real permanent SE key returns `-34018` under `swift test`, so the migration logic could never be
/// exercised against it here. Determinism comes from `FakeKeyWrap` (a reversible XOR + marker, so
/// `unwrap(wrap(x)) == x`); isolation comes from giving the store UUID-suffixed Keychain identifiers
/// (the injectable `wrappedService` and a test-scoped `legacy` `KeychainMasterKeyStore`), and a
/// `tearDown` that deletes every item these tests could have written. Nothing touches the real master
/// key, and nothing is left behind.
final class SecureEnclaveMasterKeyStoreTests: XCTestCase {
    private var wrappedService = ""
    private var legacyService = ""
    private var account = ""

    override func setUp() {
        super.setUp()
        let suffix = UUID().uuidString
        wrappedService = "ai.copynest.test.wrapped.\(suffix)"
        legacyService = "ai.copynest.test.raw.\(suffix)"
        account = "primary"
    }

    override func tearDown() {
        deleteGenericPassword(service: wrappedService, account: account)
        deleteGenericPassword(service: legacyService, account: account)
        super.tearDown()
    }

    // MARK: - builders

    private func makeLegacy() -> KeychainMasterKeyStore {
        KeychainMasterKeyStore(service: legacyService, account: account)
    }

    private func makeStore(wrap: KeyWrapping = FakeKeyWrap()) -> SecureEnclaveMasterKeyStore {
        SecureEnclaveMasterKeyStore(
            wrap: wrap,
            wrappedService: wrappedService,
            account: account,
            legacy: makeLegacy()
        )
    }

    // MARK: - 1. fresh install

    func testFreshInstallCreatesWrappedNotRaw() throws {
        let wrap = FakeKeyWrap()
        let store = makeStore(wrap: wrap)

        let (key, keyID) = try store.loadOrCreate()

        // A wrapped item was written; no raw item was ever created.
        XCTAssertNotNil(readGenericPassword(service: wrappedService, account: account))
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))
        // The wrapped blob is the fake-wrapped key, not the raw key bytes.
        let stored = try XCTUnwrap(readGenericPassword(service: wrappedService, account: account))
        let rawKey = key.withUnsafeBytes { Data($0) }
        XCTAssertNotEqual(stored, rawKey)
        XCTAssertEqual(stored, try wrap.wrap(rawKey))
        // A real keyID was minted (not the all-zero UUID).
        XCTAssertNotEqual(keyID, UUID(uuidString: "00000000-0000-0000-0000-000000000000"))
    }

    // MARK: - 2. migration raw -> wrapped, keyID preserved, raw deleted

    func testMigrationLiftsRawToWrappedPreservingKeyID() throws {
        // Seed a legacy RAW item exactly as a pre-feature install would have.
        let (rawKey, rawID) = try makeLegacy().loadOrCreate()
        XCTAssertNotNil(readGenericPassword(service: legacyService, account: account))

        let store = makeStore()
        let (migratedKey, migratedID) = try store.loadOrCreate()

        // Same key material and same keyID came back.
        XCTAssertEqual(migratedKey.withUnsafeBytes { Data($0) }, rawKey.withUnsafeBytes { Data($0) })
        XCTAssertEqual(migratedID, rawID)
        // Wrapped item now exists; the raw item was deleted (the LAST migration step).
        XCTAssertNotNil(readGenericPassword(service: wrappedService, account: account))
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))
    }

    // MARK: - 2b. keyID/AAD continuity — the security-critical one

    func testMigrationIsKeyIDAndAADContinuous() throws {
        // Seal a payload under the raw key + keyID BEFORE migration.
        let (rawKey, rawID) = try makeLegacy().loadOrCreate()
        let beforeBox = CryptoBox(key: rawKey, keyID: rawID)
        let aad = Data("item-id|public.utf8-plain-text".utf8)
        let sealed = try beforeBox.seal(Data("a secret value".utf8), aad: aad)

        // Migrate.
        let (migratedKey, migratedID) = try makeStore().loadOrCreate()

        // The migrated key + keyID still open the payload sealed before migration.
        // A changed keyID (or key) would fail this — the AAD is unchanged across the wrap.
        XCTAssertEqual(migratedID, rawID)
        let afterBox = CryptoBox(key: migratedKey, keyID: migratedID)
        XCTAssertEqual(try afterBox.open(sealed, aad: aad), Data("a secret value".utf8))
    }

    // MARK: - 3. idempotency — second run takes the steady-state path, no re-migration

    func testMigrationIsIdempotent() throws {
        let (rawKey, rawID) = try makeLegacy().loadOrCreate()

        let store = makeStore()
        let first = try store.loadOrCreate()
        // After the first run the raw item is gone, so a re-run cannot re-migrate.
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))

        let second = try store.loadOrCreate()
        XCTAssertEqual(first.key.withUnsafeBytes { Data($0) }, second.key.withUnsafeBytes { Data($0) })
        XCTAssertEqual(first.keyID, second.keyID)
        XCTAssertEqual(second.key.withUnsafeBytes { Data($0) }, rawKey.withUnsafeBytes { Data($0) })
        XCTAssertEqual(second.keyID, rawID)
    }

    // MARK: - 4. crash-safe: wrapped present + raw not yet deleted -> steady state wins, no data loss

    func testCrashAfterWrapBeforeRawDeleteReRuns() throws {
        // Simulate a crash between storeWrapped() and deleteRaw(): BOTH items present.
        let (rawKey, rawID) = try makeLegacy().loadOrCreate()
        let wrap = FakeKeyWrap()
        // Manually plant the wrapped item under the same keyID, leaving the raw item in place.
        let blob = try wrap.wrap(rawKey.withUnsafeBytes { Data($0) })
        writeGenericPassword(service: wrappedService, account: account, blob: blob, keyID: rawID)
        XCTAssertNotNil(readGenericPassword(service: wrappedService, account: account))
        XCTAssertNotNil(readGenericPassword(service: legacyService, account: account))

        // Next launch: the wrapped item exists (step 1), so it unwraps that — never re-migrates,
        // never loses the key.
        let store = makeStore(wrap: wrap)
        let (key, keyID) = try store.loadOrCreate()
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, rawKey.withUnsafeBytes { Data($0) })
        XCTAssertEqual(keyID, rawID)
        // Fix 2: the steady-state path cleans up the raw item the interrupted migration left behind,
        // so the unwrapped master key no longer lingers in the Keychain.
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))
    }

    // MARK: - 4b. steady-state unwrap must FAIL LOUD, never mint a new key over existing history

    func testSteadyStateUnwrapFailureThrowsAndDoesNotMintNewKey() throws {
        // A committed wrapped item exists (proving the SE path migrated). Plant it with a working fake.
        let seedID = UUID()
        let blob = try FakeKeyWrap().wrap(SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
        writeGenericPassword(service: wrappedService, account: account, blob: blob, keyID: seedID)
        XCTAssertNotNil(readGenericPassword(service: wrappedService, account: account))
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))

        // Its unwrap now fails with a fallback-matched OSStatus (e.g. an unsigned binary after migration).
        let failing = FailingKeyWrap(status: errSecMissingEntitlement, failsOnWrap: false)
        let store = makeStore(wrap: failing)

        // The store must THROW, not silently fall back and mint a new key over orphaned history.
        XCTAssertThrowsError(try store.loadOrCreate())

        // No raw item was written (no new key minted) and the wrapped item is untouched.
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))
        XCTAssertEqual(readGenericPassword(service: wrappedService, account: account), blob)
    }

    // MARK: - 5. steady state: only a wrapped item present -> unwrap it, no migration

    func testSteadyStateUnwrapsExistingWrapped() throws {
        let wrap = FakeKeyWrap()
        // First run creates the wrapped item (fresh install).
        let store = makeStore(wrap: wrap)
        let created = try store.loadOrCreate()
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))

        // A brand-new store instance over the SAME wrapped item returns the same key by unwrapping.
        let reopened = makeStore(wrap: wrap)
        let loaded = try reopened.loadOrCreate()
        XCTAssertEqual(loaded.key.withUnsafeBytes { Data($0) }, created.key.withUnsafeBytes { Data($0) })
        XCTAssertEqual(loaded.keyID, created.keyID)
    }

    // MARK: - 6. rotate mints a new keyID and replaces the wrapped blob

    func testRotateMintsNewKeyIDAndReplacesWrapped() throws {
        let store = makeStore()
        let original = try store.loadOrCreate()
        let originalBlob = try XCTUnwrap(readGenericPassword(service: wrappedService, account: account))

        let rotated = try store.rotate()

        XCTAssertNotEqual(rotated.keyID, original.keyID)
        XCTAssertNotEqual(rotated.key.withUnsafeBytes { Data($0) }, original.key.withUnsafeBytes { Data($0) })
        // The wrapped blob on disk was replaced; the old key no longer round-trips out.
        let newBlob = try XCTUnwrap(readGenericPassword(service: wrappedService, account: account))
        XCTAssertNotEqual(newBlob, originalBlob)
        let reloaded = try makeStore().loadOrCreate()
        XCTAssertEqual(reloaded.keyID, rotated.keyID)
        XCTAssertEqual(reloaded.key.withUnsafeBytes { Data($0) }, rotated.key.withUnsafeBytes { Data($0) })
    }

    // MARK: - 7. the key round-trips through wrap -> store -> unwrap byte-for-byte

    func testKeyMaterialRoundTripsThroughWrapUnwrap() throws {
        let wrap = FakeKeyWrap()
        let store = makeStore(wrap: wrap)
        let (created, _) = try store.loadOrCreate()

        // Reopen and unwrap: the bytes returned equal the bytes first minted.
        let (loaded, _) = try makeStore(wrap: wrap).loadOrCreate()
        XCTAssertEqual(loaded.withUnsafeBytes { Data($0) }, created.withUnsafeBytes { Data($0) })
        // And the fake's own reversibility holds, independent of the store.
        let raw = created.withUnsafeBytes { Data($0) }
        XCTAssertEqual(try wrap.unwrap(wrap.wrap(raw)), raw)
    }

    // MARK: - 5 (decision-4). runtime software fallback on -34018 / errSecUnimplemented

    func testMissingEntitlementFallsBackToSoftwareWithoutMigrating() throws {
        // Seed a raw item so we can prove the fallback does NOT migrate/delete it.
        let (rawKey, rawID) = try makeLegacy().loadOrCreate()

        // A wrap provider that fails as the permanent-key create does in an unsigned binary.
        let failing = FailingKeyWrap(status: errSecMissingEntitlement)
        let store = makeStore(wrap: failing)

        // loadOrCreate() returns a working software key instead of throwing...
        let (key, keyID) = try store.loadOrCreate()
        // ...and that key is the legacy software (raw) key — the fallback uses the raw item as today.
        XCTAssertEqual(key.withUnsafeBytes { Data($0) }, rawKey.withUnsafeBytes { Data($0) })
        XCTAssertEqual(keyID, rawID)
        // The fallback must NOT migrate: the raw item is untouched and no wrapped item was written.
        XCTAssertNotNil(readGenericPassword(service: legacyService, account: account))
        XCTAssertNil(readGenericPassword(service: wrappedService, account: account))
    }

    func testUnimplementedAlsoFallsBackToSoftware() throws {
        // No SE token (older Intel): errSecUnimplemented also triggers the software path.
        let failing = FailingKeyWrap(status: errSecUnimplemented)
        let store = makeStore(wrap: failing)

        let (key, _) = try store.loadOrCreate()
        // Fresh install on the software path: a working key, stored under the raw (legacy) service.
        XCTAssertEqual(key.bitCount, 256)
        XCTAssertNotNil(readGenericPassword(service: legacyService, account: account))
        XCTAssertNil(readGenericPassword(service: wrappedService, account: account))
    }

    func testNonFallbackErrorPropagates() throws {
        // An unrelated wrap failure is a real fault and must NOT be swallowed into the software path.
        let failing = FailingKeyWrap(status: errSecParam)
        let store = makeStore(wrap: failing)
        XCTAssertThrowsError(try store.loadOrCreate())
        // Nothing was written on either service.
        XCTAssertNil(readGenericPassword(service: legacyService, account: account))
        XCTAssertNil(readGenericPassword(service: wrappedService, account: account))
    }

    func testRotateAlsoFallsBackOnMissingEntitlement() throws {
        let failing = FailingKeyWrap(status: errSecMissingEntitlement)
        let store = makeStore(wrap: failing)
        let (key, _) = try store.rotate()
        XCTAssertEqual(key.bitCount, 256)
        // rotate() fell back to the software store, which wrote the raw item.
        XCTAssertNotNil(readGenericPassword(service: legacyService, account: account))
        XCTAssertNil(readGenericPassword(service: wrappedService, account: account))
    }
}
#endif
