// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-21 coverage (thin spot 2): a drift-catcher pinning that `loadOrCreate()` and
// `loadOrCreateReporting()` agree on EVERY outcome. The software store shares one `load(using:)`
// helper between the two entry points, but the Secure-Enclave store DUPLICATES its four-arm control
// flow in `loadOrCreateReporting()` (a deliberate choice, but one a future edit could silently drift).
// This table pins that both entry points, over the SAME scripted fake state, produce identical key
// bytes + keyID on success and the same thrown error class on failure -- so a divergence between the
// plain and the reporting path fails a test instead of shipping a lying provenance line over wrong bytes.
//
// Determinism: every scenario is a single-shot seed of fixed fixture bytes into a fresh two-domain fake
// client (no pre-run to lay state, no hardware, no host keychain). Each entry point runs on its own
// fresh client, so the two calls never share mutable state; identical fixtures make the outcomes comparable.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyReportingParityTests: XCTestCase {
    private func freshCoords() -> (FakeKeychainItemClient, ItemCoordinates, ItemCoordinates) {
        let suffix = UUID().uuidString
        return (FakeKeychainItemClient(),
                ItemCoordinates(service: "ai.copynest.test.wrapped.\(suffix)", account: "primary"),
                ItemCoordinates(service: "ai.copynest.test.raw.\(suffix)", account: "primary"))
    }

    /// Run both entry points on independent fresh scenarios and assert they agree with each other AND
    /// with the expected fixture key/keyID. Fable-review FIX A: `build()` returns the `MasterKeyStoring`
    /// EXISTENTIAL (mirroring `MasterKeyStoreFactory.make()` / `AppDelegate.bootstrap()`'s own call
    /// shape), and `report` is fetched by calling `loadOrCreateReporting()` on THAT existential value --
    /// so asserting on `report.provenance`/`report.events` here is exactly the drift-catcher that would
    /// have failed before FIX A (when the method was only a protocol extension, the existential call
    /// silently ran the default body instead of the concrete override).
    private func assertSuccessParity(
        key expectedKey: Data, keyID expectedKeyID: UUID, provenance expectedProvenance: KeyProvenance,
        _ build: () -> MasterKeyStoring, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) throws {
        let plain = try build().loadOrCreate()
        let report = try build().loadOrCreateReporting()
        let plainKey = plain.key.withUnsafeBytes { Data($0) }
        let reportKey = report.key.withUnsafeBytes { Data($0) }
        XCTAssertEqual(plainKey, expectedKey, "\(what): loadOrCreate key bytes", file: file, line: line)
        XCTAssertEqual(reportKey, expectedKey, "\(what): loadOrCreateReporting key bytes", file: file, line: line)
        XCTAssertEqual(plain.keyID, expectedKeyID, "\(what): loadOrCreate keyID", file: file, line: line)
        XCTAssertEqual(report.keyID, expectedKeyID, "\(what): loadOrCreateReporting keyID", file: file, line: line)
        XCTAssertEqual(plainKey, reportKey, "\(what): the two entry points must agree on key bytes", file: file, line: line)
        XCTAssertEqual(plain.keyID, report.keyID, "\(what): the two entry points must agree on keyID", file: file, line: line)
        XCTAssertEqual(report.provenance, expectedProvenance,
                       "\(what): loadOrCreateReporting() through the existential must report the CONCRETE " +
                       "override's provenance, not the extension default's re-derived guess", file: file, line: line)
    }

    /// Both entry points must throw the same error class over the same scripted failure state.
    private func assertThrowParity(
        _ build: () -> MasterKeyStoring, matches match: @escaping (Error) -> Bool, _ what: String,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertThrowsError(try build().loadOrCreate(), "\(what): loadOrCreate must throw", file: file, line: line) {
            XCTAssertTrue(match($0), "\(what): loadOrCreate threw the wrong error class: \($0)", file: file, line: line)
        }
        XCTAssertThrowsError(try build().loadOrCreateReporting(), "\(what): loadOrCreateReporting must throw", file: file, line: line) {
            XCTAssertTrue(match($0), "\(what): loadOrCreateReporting threw the wrong error class: \($0)", file: file, line: line)
        }
    }

    private func isCorruptItem(_ error: Error) -> Bool {
        if case KeychainMasterKeyStore.KeyError.corruptItem = error { return true }
        if case SecureEnclaveWrapError.corruptItem = error { return true }
        return false
    }

    private func isMigratedElsewhere(_ error: Error) -> Bool {
        if case KeychainMasterKeyStore.KeyError.migratedElsewhere = error { return true }
        if case SecureEnclaveWrapError.migratedElsewhere = error { return true }
        return false
    }

    // MARK: - Secure-Enclave store: the duplicated four-arm control flow must match on every arm.

    func testSEStoreSteadyStateParity() throws {
        try assertSuccessParity(key: MasterKeyFixture.keyBytes, keyID: MasterKeyFixture.keyID, provenance: .secureEnclave, {
            let (client, wc, rc) = self.freshCoords()
            client.seed(try! MasterKeyFixture.wrappedRecord(), wc, domain: .dataProtection)
            return SecureEnclaveMasterKeyStore(client: client, wrap: FakeKeyWrap(),
                                               wrappedCoordinates: wc, rawCoordinates: rc)
        }, "SE steady-state (committed wrapped item)")
    }

    func testSEStoreMigrationParity() throws {
        try assertSuccessParity(key: MasterKeyFixture.keyBytes, keyID: MasterKeyFixture.keyID, provenance: .secureEnclave, {
            let (client, wc, rc) = self.freshCoords()
            client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                        rc, domain: .dataProtection)
            return SecureEnclaveMasterKeyStore(client: client, wrap: FakeKeyWrap(),
                                               wrappedCoordinates: wc, rawCoordinates: rc)
        }, "SE migration (legacy raw item wrapped into DP)")
    }

    func testSEStoreSoftwareFallbackParity() throws {
        // A seeded legacy raw key + a wrap that fails with -34018: both entry points degrade to the
        // software legacy store and return the SAME seeded key/keyID (only the provenance differs).
        try assertSuccessParity(key: MasterKeyFixture.keyBytes, keyID: MasterKeyFixture.keyID,
                                provenance: .softwareFallback(errSecMissingEntitlement), {
            let (client, wc, rc) = self.freshCoords()
            client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                        rc, domain: .dataProtection)
            return SecureEnclaveMasterKeyStore(client: client, wrap: FailingKeyWrap(status: errSecMissingEntitlement),
                                               wrappedCoordinates: wc, rawCoordinates: rc)
        }, "SE software fallback (-34018 on wrap)")
    }

    func testSEStoreCorruptItemParity() {
        // A committed wrapped item whose keyID attribute is missing: both entry points must fail loud
        // with the SAME corruptItem class, never one succeeding while the other throws.
        assertThrowParity({
            let (client, wc, rc) = self.freshCoords()
            let blob = try! FakeKeyWrap().wrap(MasterKeyFixture.keyBytes)
            client.seed(KeyItemRecord(value: blob, generic: Data()), wc, domain: .legacyFile)
            return SecureEnclaveMasterKeyStore(client: client, wrap: FakeKeyWrap(),
                                               wrappedCoordinates: wc, rawCoordinates: rc)
        }, matches: isCorruptItem, "SE corrupt wrapped item (missing keyID)")
    }

    // MARK: - software store: the two entry points share `load(using:)`, so parity is structural --
    // pin it anyway so a future split into two bodies can't silently diverge.

    func testSoftwareStoreSteadyStateParity() throws {
        try assertSuccessParity(key: MasterKeyFixture.keyBytes, keyID: MasterKeyFixture.keyID, provenance: .software, {
            let (client, _, rc) = self.freshCoords()
            client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                        rc, domain: .dataProtection)
            return KeychainMasterKeyStore(client: client, coordinates: rc)
        }, "software steady-state (committed raw item)")
    }

    func testSoftwareStoreCorruptItemParity() {
        assertThrowParity({
            let (client, _, rc) = self.freshCoords()
            client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data()), rc, domain: .legacyFile)
            return KeychainMasterKeyStore(client: client, coordinates: rc)
        }, matches: isCorruptItem, "software corrupt item (missing keyID)")
    }

    func testSoftwareStoreTombstoneParity() {
        assertThrowParity({
            let (client, _, rc) = self.freshCoords()
            client.seed(KeyItemRecord(value: MasterKeyFixture.keyIDGeneric, generic: MasterKeyFixture.keyIDGeneric),
                        tombstoneCoordinates(for: rc), domain: .legacyFile)
            return KeychainMasterKeyStore(client: client, coordinates: rc)
        }, matches: isMigratedElsewhere, "software tombstone (committed elsewhere)")
    }
}
#endif
