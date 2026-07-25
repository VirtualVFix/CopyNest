// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-21 H tests 14, 20, 21: the key-store reporting seam (kills the lying "(Secure Enclave)" launch
// line, C4/F6), the release-armed fallback-notice decision (D), and the dedicated tombstone error case
// (C5). Drives the fix-20 two-domain fake client. COMPILE-FAIL RED until green (G steps 5-6) adds:
//
//   enum KeyProvenance: Equatable, Sendable { case secureEnclave, software, softwareFallback(OSStatus) }
//   enum KeyStoreEvent: Equatable, Sendable { case dpMigrationDeferred(role: String, status: OSStatus) }
//   struct MasterKeyLoadReport { let key: SymmetricKey; let keyID: UUID
//       let provenance: KeyProvenance; let events: [KeyStoreEvent] }
//   MasterKeyStoring.loadOrCreateReporting() throws -> MasterKeyLoadReport   // defaulted extension
//   KeychainItemEngine.onEvent: ((KeyStoreEvent) -> Void)?                   // default nil
//   KeychainEngineError.tombstoned                                          // instead of synthesized -34018
//   KeychainMasterKeyStore.KeyError.migratedElsewhere                       // mapped from .tombstoned
//   SecureEnclaveWrapError.migratedElsewhere                                // mapped from .tombstoned
//   secureEnclaveFallbackNoticeShouldPost(provenance:isDebugBuild:) -> Bool // release-armed, DEBUG-quiet
//
// The two SE-store `.absent` tombstone arms are flipped in place (MasterKeyDataProtectionMigrationTests
// .testTombstonePresentAndDPAbsentFailsLoud and MasterKeyMigrationFailureTests
// .testFreshSignedInstallThenUnsignedRunFailsLoudOnTombstoneWhenDPReportsAbsent); test 21 here adds the
// software-store arm (no existing test covered it) and keeps fail-loud + no-mint.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyReportingTests: XCTestCase {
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

    private func tombstone(for coords: ItemCoordinates) -> ItemCoordinates { tombstoneCoordinates(for: coords) }

    // MARK: - Fable review FIX A (CRITICAL): AppDelegate calls `loadOrCreateReporting()` through the
    // `MasterKeyStoring` EXISTENTIAL (`MasterKeyStoreFactory.make()` returns `MasterKeyStoring`), never
    // the concrete type. Before `loadOrCreateReporting()` was a protocol REQUIREMENT, a call through an
    // existential statically bound to the protocol EXTENSION's default body -- which re-derives
    // provenance via `self is SecureEnclaveMasterKeyStore` (still true on a software-fallback launch, so
    // it lies "(Secure Enclave)") and always returns `events: []` -- so the concrete overrides at
    // MasterKeyStore.swift/SecureEnclaveMasterKeyStore.swift never ran in production. This mirrors
    // AppDelegate's own call shape exactly (`let keyStore = MasterKeyStoreFactory.make()` then
    // `keyStore.loadOrCreateReporting()`) rather than calling the concrete type directly like the tests
    // above do (which is why they didn't catch this).
    func testReportingThroughTheExistentialDispatchesToTheConcreteOverride() throws {
        // A legacy-only raw item that can't migrate to DP (produces a dpMigrationDeferred event once the
        // fallback degrades to the legacy store) plus a wrap failure that forces the SE store's
        // software-fallback branch: exactly what a mis-signed release launch looks like.
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                    rawCoords, domain: .legacyFile)
        client.scriptAddStatus(errSecMissingEntitlement, rawCoords, domain: .dataProtection)

        let store: MasterKeyStoring = seStore(wrap: FailingKeyWrap(status: errSecMissingEntitlement))
        let report = try store.loadOrCreateReporting()

        XCTAssertEqual(report.provenance, .softwareFallback(errSecMissingEntitlement),
                       "through the existential the CONCRETE override must run; the extension default " +
                       "would report .secureEnclave since `self is SecureEnclaveMasterKeyStore` is still true")
        XCTAssertFalse(report.events.isEmpty,
                       "the extension default always returns events: []; the concrete override must carry " +
                       "the legacy store's dpMigrationDeferred event through the existential call")
    }

    // MARK: - 20. provenance is truthful on all three arms. SECURITY PIN (kills the lying launch line).

    func testSEFallbackArmReportsSoftwareFallbackProvenance() throws {
        // (a) The unsigned/mis-signed fallback: the permanent-SE-key create fails with -34018, so the
        // store degrades to the software legacy key. The report must SAY so, not claim Secure Enclave.
        let fallbackReport = try seStore(wrap: FailingKeyWrap(status: errSecMissingEntitlement)).loadOrCreateReporting()
        XCTAssertEqual(fallbackReport.provenance, .softwareFallback(errSecMissingEntitlement),
                       "a -34018 fallback reports softwareFallback, never Secure Enclave")
        XCTAssertEqual(fallbackReport.key.bitCount, 256, "the dev loop still gets a working software key")
    }

    func testSteadyStateSEArmReportsSecureEnclaveProvenance() throws {
        // (b) A committed wrapped item unwraps cleanly: genuine Secure Enclave.
        client.seed(try MasterKeyFixture.wrappedRecord(), wrappedCoords, domain: .dataProtection)
        let report = try seStore(wrap: FakeKeyWrap()).loadOrCreateReporting()
        XCTAssertEqual(report.provenance, .secureEnclave)
        XCTAssertEqual(report.keyID, MasterKeyFixture.keyID)
        XCTAssertTrue(report.events.isEmpty, "a clean steady-state resolve emits no key-store event")
    }

    func testSoftwareStoreReportsSoftwareProvenance() throws {
        let report = try KeychainMasterKeyStore(client: client, coordinates: rawCoords).loadOrCreateReporting()
        XCTAssertEqual(report.provenance, .software, "the software store reports software, never Secure Enclave")
        XCTAssertEqual(report.key.bitCount, 256)
    }

    // Companion: the DP-add-failure arm emits dpMigrationDeferred(role:status:) with role + status only.
    func testDPMigrationDeferredEventCarriesRoleAndStatusOnly() throws {
        // A legacy-only raw item that can't migrate into DP (the -34018 dev-loop steady state): stay on
        // legacy, retry next launch, and emit ONE deferred event carrying the status (metadata only).
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                    rawCoords, domain: .legacyFile)
        client.scriptAddStatus(errSecMissingEntitlement, rawCoords, domain: .dataProtection)

        let report = try KeychainMasterKeyStore(client: client, coordinates: rawCoords).loadOrCreateReporting()

        XCTAssertEqual(report.events.count, 1, "one deferred-migration event on the failed DP add")
        guard case .dpMigrationDeferred(_, let status)? = report.events.first else {
            return XCTFail("expected a dpMigrationDeferred event, got \(report.events)")
        }
        XCTAssertEqual(status, errSecMissingEntitlement, "the event carries the OSStatus (metadata), never key bytes")
        XCTAssertEqual(report.key.withUnsafeBytes { Data($0) }, MasterKeyFixture.keyBytes, "the legacy key still loads")
    }

    // MARK: - 14. the fallback-notice post decision is a pure function of (provenance, isDebugBuild):
    // release posts, DEBUG stays quiet, non-fallback provenance never posts. (Release-louder: D.)

    func testFallbackNoticeDecisionIsReleaseArmedOnly() {
        XCTAssertTrue(secureEnclaveFallbackNoticeShouldPost(
            provenance: .softwareFallback(errSecMissingEntitlement), isDebugBuild: false),
            "a release build posts the standing-downgrade advisory")
        XCTAssertFalse(secureEnclaveFallbackNoticeShouldPost(
            provenance: .softwareFallback(errSecMissingEntitlement), isDebugBuild: true),
            "a DEBUG build stays quiet on the notice (the -34018 fallback is the unconditional dev-loop steady state)")
        XCTAssertFalse(secureEnclaveFallbackNoticeShouldPost(provenance: .secureEnclave, isDebugBuild: false),
                       "genuine Secure Enclave never posts")
        XCTAssertFalse(secureEnclaveFallbackNoticeShouldPost(provenance: .software, isDebugBuild: false),
                       "a plain software store (older Intel) never posts")
    }

    // MARK: - 21. the tombstone block throws its DEDICATED case, not a synthesized OSStatus (software arm).

    func testTombstoneBlockThrowsDedicatedCaseNotSynthesizedStatus() {
        // Tombstone present (committed DP state exists), DP `.absent` to this process, legacy empty: the
        // failIfTombstoned door. Today it synthesizes errSecMissingEntitlement; green throws the dedicated
        // tombstone case, mapped to KeyError.migratedElsewhere. Fail-loud + no-mint stay TRUE.
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyIDGeneric, generic: MasterKeyFixture.keyIDGeneric),
                    tombstone(for: rawCoords), domain: .legacyFile)

        XCTAssertThrowsError(try KeychainMasterKeyStore(client: client, coordinates: rawCoords).loadOrCreate(),
                             "committed-elsewhere state must fail loud, never mint") { error in
            if case KeychainMasterKeyStore.KeyError.keychainFailure(errSecMissingEntitlement) = error {
                XCTFail("tombstone block surfaced synthesized keychainFailure(errSecMissingEntitlement); a tombstone is not an OS status")
            }
            guard case KeychainMasterKeyStore.KeyError.migratedElsewhere = error else {
                return XCTFail("expected KeyError.migratedElsewhere, got \(error)")
            }
        }
        XCTAssertTrue(client.addedServices.isEmpty, "no fresh software key minted over committed-elsewhere state")
    }

    // MARK: - Fable review FIX D (LOW 4): `bootstrap()`'s catch is a bare `NSApp.presentError(error)`, so
    // the tombstone error needs its OWN truthful message (security-arch.md §F's claim that bootstrap
    // presents a truthful "migrated elsewhere" message only holds once the error itself carries one).
    // Metadata only: a fixed string, no dynamic values (no OSStatus, no coordinate, no key bytes).

    func testMigratedElsewhereErrorsCarryATruthfulDescriptionWithNoKeyMaterial() throws {
        let errors: [Error] = [KeychainMasterKeyStore.KeyError.migratedElsewhere, SecureEnclaveWrapError.migratedElsewhere]
        for error in errors {
            let localized = try XCTUnwrap(error as? LocalizedError, "\(error) must conform to LocalizedError")
            let description = try XCTUnwrap(localized.errorDescription, "\(error) must carry a non-nil errorDescription")
            XCTAssertFalse(description.isEmpty)
            XCTAssertTrue(description.localizedCaseInsensitiveContains("signed"),
                          "the description names the real remedy (run the signed app), not a raw enum/OSStatus")
            XCTAssertFalse(description.contains("-34018"), "no OSStatus rides in the message: it never even ran")
            XCTAssertFalse(description.contains(MasterKeyFixture.keyBytes.base64EncodedString()),
                           "sentinel: the description is a fixed string, never key material")
        }
    }

    // MARK: - §6 sentinel sweep, provenance/log-line arm: the provenance value, the dpMigrationDeferred
    // event, and the fallback notice carry NO key material (metadata only). Also pins the event's role.

    func testProvenanceAndEventStringsCarryNoKeyMaterial() throws {
        // The DP-deferred software path: a seeded legacy key + a scripted -34018 DP add, so there is a
        // real returned key AND a real event to sweep. The needles are THIS report's own key bytes.
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric),
                    rawCoords, domain: .legacyFile)
        client.scriptAddStatus(errSecMissingEntitlement, rawCoords, domain: .dataProtection)
        let report = try KeychainMasterKeyStore(client: client, coordinates: rawCoords).loadOrCreateReporting()

        // Thin-spot pin (role + status only): the deferred event names the raw coordinate, never bytes.
        guard case .dpMigrationDeferred(let role, let status)? = report.events.first else {
            return XCTFail("expected a dpMigrationDeferred event, got \(report.events)")
        }
        XCTAssertEqual(role, "raw", "the deferred event names which coordinate stalled (metadata)")
        XCTAssertEqual(status, errSecMissingEntitlement)

        let keyBytes = report.key.withUnsafeBytes { Data($0) }
        let keyHex = keyBytes.map { String(format: "%02x", $0) }.joined()
        let keyB64 = keyBytes.base64EncodedString()
        var strings = [String(describing: report.provenance), String(reflecting: report.provenance)]
        for event in report.events { strings.append(String(describing: event)); strings.append(String(reflecting: event)) }
        let fallback = UserNotice.secureEnclaveFallback()
        strings.append(contentsOf: [fallback.title, fallback.message] + fallback.actions.map(\.title))

        for text in strings {
            XCTAssertFalse(text.contains(keyHex), "provenance/event/notice string leaked key material (hex): \(text)")
            XCTAssertFalse(text.contains(keyB64), "provenance/event/notice string leaked key material (base64): \(text)")
        }
    }
}
#endif
