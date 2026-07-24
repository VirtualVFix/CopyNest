// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 coverage (thin spots 7 + 9): the KeychainItemEngine directly, at the unit level -
// cleanupAcrossBothDomains partial-failure and presence-gating semantics, validate() mapping every
// KeyItemCorruption shape, and peekAcrossDomains when the two domains disagree (no migration side
// effect, decision C6). Plus the value-type equality that the migration verify gate actually depends on.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class KeychainItemEngineUnitTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var coords: ItemCoordinates!
    private var engine: KeychainItemEngine!

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        coords = ItemCoordinates(service: "ai.copynest.test.engine.\(UUID().uuidString)", account: "primary")
        engine = KeychainItemEngine(client: client, coordinates: coords)
    }

    private func valid() -> KeyItemRecord {
        KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric)
    }

    // MARK: - cleanupAcrossBothDomains: presence-gated, partial-failure tolerant.

    func testCleanupIssuesNoDeleteWhenNothingIsPresent() {
        engine.cleanupAcrossBothDomains()
        XCTAssertTrue(client.ops(.delete).isEmpty, "the cleanup is presence-gated: no item, no delete op")
    }

    func testCleanupDeletesOnlyThePresentDomain() {
        client.seed(valid(), coords, domain: .legacyFile)
        engine.cleanupAcrossBothDomains()
        let deletes = client.ops(.delete)
        XCTAssertEqual(deletes.count, 1, "only the populated domain is deleted")
        XCTAssertEqual(deletes.first?.domain, .legacyFile)
        XCTAssertNil(client.peek(coords, domain: .legacyFile))
    }

    func testCleanupToleratesAPartialFailureAndStillClearsTheOtherDomain() {
        client.seed(valid(), coords, domain: .dataProtection)
        client.seed(valid(), coords, domain: .legacyFile)
        // The DP delete faults; the best-effort cleanup must still clear the legacy domain.
        client.scriptDeleteStatus(errSecInteractionNotAllowed, coords, domain: .dataProtection)

        engine.cleanupAcrossBothDomains()

        XCTAssertNotNil(client.peek(coords, domain: .dataProtection), "the faulted DP delete left its item")
        XCTAssertNil(client.peek(coords, domain: .legacyFile), "the other domain is still cleared despite the partial failure")
        XCTAssertEqual(client.ops(.delete).count, 2, "both domains were attempted")
    }

    // MARK: - validate() maps every corruption shape, and returns the UUID on the happy path.

    func testValidateMapsMissingValueData() {
        assertCorrupt(.missingValueData, KeyItemRecord(value: Data(), generic: MasterKeyFixture.keyIDGeneric))
    }

    func testValidateMapsMissingKeyID() {
        assertCorrupt(.missingKeyID, KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data()))
    }

    func testValidateMapsUnparseableKeyIDForNonUUIDText() {
        // Valid UTF-8, but not a UUID string.
        assertCorrupt(.unparseableKeyID, KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data("not-a-uuid".utf8)))
    }

    func testValidateMapsUnparseableKeyIDForNonUTF8Bytes() {
        // Not even decodable as UTF-8: the other sub-branch of the same guard.
        assertCorrupt(.unparseableKeyID, KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data([0xFF, 0xFE, 0xFD])))
    }

    func testValidateReturnsUUIDOnValidRecord() throws {
        XCTAssertEqual(try engine.validate(valid()), MasterKeyFixture.keyID)
    }

    private func assertCorrupt(_ expected: KeyItemCorruption, _ record: KeyItemRecord,
                               file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try engine.validate(record), file: file, line: line) { error in
            guard case KeychainEngineError.corrupt(let corruption) = error else {
                return XCTFail("expected corrupt(\(expected)), got \(type(of: error))", file: file, line: line)
            }
            XCTAssertEqual(corruption, expected, file: file, line: line)
        }
    }

    // MARK: - peekAcrossDomains: DP authoritative, no migration side effect (decision C6).

    func testPeekReturnsNilWhenBothDomainsEmpty() throws {
        XCTAssertNil(try engine.peekAcrossDomains())
    }

    func testPeekOnLegacyOnlyDoesNotMigrateToDataProtection() throws {
        client.seed(valid(), coords, domain: .legacyFile)

        let result = try engine.peekAcrossDomains()

        XCTAssertEqual(result?.record, valid(), "the legacy record is returned as-is")
        XCTAssertTrue(client.ops(.add).isEmpty, "peek must NOT migrate the raw coordinate into DP (decision C6)")
        XCTAssertTrue(client.ops(.delete).isEmpty, "peek is read-only, it never deletes")
    }

    func testPeekPrefersDataProtectionWhenDomainsDisagree() throws {
        let dp = KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric)
        let legacy = KeyItemRecord(value: MasterKeyFixture.winnerKeyBytes, generic: MasterKeyFixture.winnerKeyIDGeneric)
        client.seed(dp, coords, domain: .dataProtection)
        client.seed(legacy, coords, domain: .legacyFile)

        let result = try engine.peekAcrossDomains()

        XCTAssertEqual(result?.record, dp, "DP is authoritative when the domains hold different records")
        XCTAssertEqual(result?.keyID, MasterKeyFixture.keyID)
    }

    func testPeekFallsToLegacyWhenDPPresenceIsStaleAndFetchIsNil() throws {
        // presence says present, but the item is gone by fetch time: fall through to legacy, never crash.
        client.overridePresence(.present, coords, domain: .dataProtection)
        client.seed(valid(), coords, domain: .legacyFile)

        XCTAssertEqual(try engine.peekAcrossDomains()?.record, valid())
    }

    // MARK: - spot 9: the value-type equality the migration verify gate depends on.

    func testKeyItemRecordEqualityGovernsTheVerifyGate() {
        let base = valid()
        XCTAssertEqual(base, KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric))
        XCTAssertNotEqual(base, KeyItemRecord(value: MasterKeyFixture.winnerKeyBytes, generic: MasterKeyFixture.keyIDGeneric),
                          "a differing value must break equality (verify would reject the DP twin)")
        XCTAssertNotEqual(base, KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.winnerKeyIDGeneric),
                          "a differing keyID attribute must break equality too")
    }

    func testItemPresenceEqualityGatesCleanup() {
        XCTAssertEqual(ItemPresence.present, .present)
        XCTAssertNotEqual(ItemPresence.present, .absent)
        XCTAssertNotEqual(ItemPresence.error(errSecIO), .present, "an error presence must not read as present (cleanup would skip it)")
        XCTAssertEqual(ItemPresence.error(errSecIO), .error(errSecIO))
        XCTAssertNotEqual(ItemPresence.error(errSecIO), .error(errSecMissingEntitlement))
    }
}
#endif
