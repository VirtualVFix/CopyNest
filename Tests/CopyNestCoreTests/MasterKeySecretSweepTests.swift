// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 coverage (thin spot 8, §6): a sentinel sweep across the new key-store error surface. Seed
// distinctive "key material" and a distinctive keyID, drive every error path (corrupt shapes, OS-status
// faults, unwrap failure), and assert the sentinel never rides inside a thrown error's description. The
// new surface does no logging of its own (verified: no os_log/Logger in the engine, stores, or factory),
// so an error's string forms are the only channel by which key bytes could escape - and they must not.

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeySecretSweepTests: XCTestCase {
    // A recognisable stand-in for key material and for a keyID. If either ever appears in an error
    // string, the sweep fails - key bytes (and even the keyID metadata) must never ride an error.
    private let valueSentinel = Data(repeating: 0xD1, count: 32)
    private let keyIDSentinel = "SWEEPSENTINELKEYID-not-a-uuid"

    private func coords() -> ItemCoordinates {
        ItemCoordinates(service: "ai.copynest.test.sweep.\(UUID().uuidString)", account: "primary")
    }

    private func capture(_ block: () throws -> Any) -> Error? {
        do { _ = try block(); return nil } catch { return error }
    }

    /// Every string projection an error could leak through.
    private func projections(_ error: Error) -> [String] {
        [String(describing: error), String(reflecting: error), error.localizedDescription]
    }

    private func assertClean(_ error: Error, file: StaticString = #filePath, line: UInt = #line) {
        let valueHex = valueSentinel.map { String(format: "%02x", $0) }.joined()
        let valueB64 = valueSentinel.base64EncodedString()
        for text in projections(error) {
            XCTAssertFalse(text.contains(valueHex), "key-material hex leaked into an error: \(error)", file: file, line: line)
            XCTAssertFalse(text.contains(valueB64), "key-material base64 leaked into an error: \(error)", file: file, line: line)
            XCTAssertFalse(text.contains(keyIDSentinel), "keyID leaked into an error: \(error)", file: file, line: line)
        }
    }

    // MARK: - drive every error path and sweep each thrown error.

    func testNoKeyMaterialLeaksAcrossEveryErrorPath() throws {
        var errors: [Error] = []

        // 1. software store: unparseable keyID (value + generic both sentinel-shaped).
        let c1 = coords(); let cl1 = FakeKeychainItemClient()
        cl1.seed(KeyItemRecord(value: valueSentinel, generic: Data(keyIDSentinel.utf8)), c1, domain: .legacyFile)
        errors.append(try XCTUnwrap(capture { try KeychainMasterKeyStore(client: cl1, coordinates: c1).loadOrCreate() }))

        // 2. software store: missing value data (the value channel empty, generic sentinel).
        let c2 = coords(); let cl2 = FakeKeychainItemClient()
        cl2.seed(KeyItemRecord(value: Data(), generic: Data(keyIDSentinel.utf8)), c2, domain: .legacyFile)
        errors.append(try XCTUnwrap(capture { try KeychainMasterKeyStore(client: cl2, coordinates: c2).loadOrCreate() }))

        // 3. software store: a real OS-status fetch fault.
        let c3 = coords(); let cl3 = FakeKeychainItemClient()
        cl3.scriptFetchStatus(errSecInteractionNotAllowed, c3, domain: .dataProtection)
        cl3.scriptFetchStatus(errSecInteractionNotAllowed, c3, domain: .legacyFile)
        cl3.overridePresence(.present, c3, domain: .legacyFile)
        errors.append(try XCTUnwrap(capture { try KeychainMasterKeyStore(client: cl3, coordinates: c3).loadOrCreate() }))

        // 4. SE store: corrupt wrapped item (sentinel blob, missing keyID).
        let w4 = coords(); let r4 = coords(); let cl4 = FakeKeychainItemClient()
        cl4.seed(KeyItemRecord(value: valueSentinel, generic: Data()), w4, domain: .legacyFile)
        errors.append(try XCTUnwrap(capture {
            try SecureEnclaveMasterKeyStore(client: cl4, wrap: FakeKeyWrap(), wrappedCoordinates: w4, rawCoordinates: r4).loadOrCreate()
        }))

        // 5. SE store: steady-state unwrap failure (a wrapped item whose unwrap dies).
        let w5 = coords(); let r5 = coords(); let cl5 = FakeKeychainItemClient()
        cl5.seed(KeyItemRecord(value: valueSentinel, generic: MasterKeyFixture.keyIDGeneric), w5, domain: .dataProtection)
        errors.append(try XCTUnwrap(capture {
            try SecureEnclaveMasterKeyStore(client: cl5, wrap: FailingKeyWrap(status: errSecMissingEntitlement, failsOnWrap: false),
                                            wrappedCoordinates: w5, rawCoordinates: r5).loadOrCreate()
        }))

        // 6. engine.validate directly: unparseable keyID carrying the sentinel generic.
        let c6 = coords()
        let engine = KeychainItemEngine(client: FakeKeychainItemClient(), coordinates: c6)
        errors.append(try XCTUnwrap(capture { try engine.validate(KeyItemRecord(value: valueSentinel, generic: Data(keyIDSentinel.utf8))) }))

        XCTAssertEqual(errors.count, 6, "every intended error path threw")
        for error in errors { assertClean(error) }
    }

    // MARK: - the one metadata that DOES surface is field-shape names only, never a length/byte.

    func testCorruptionRawValuesAreFieldShapeNamesOnly() {
        for corruption in [KeyItemCorruption.missingValueData, .missingKeyID, .unparseableKeyID] {
            let raw = corruption.rawValue
            XCTAssertFalse(raw.contains(where: \.isNumber), "a corruption label must carry no length/byte digit: \(raw)")
            XCTAssertFalse(raw.isEmpty)
        }
        XCTAssertEqual(KeyItemCorruption.missingValueData.rawValue, "missingValueData")
        XCTAssertEqual(KeyItemCorruption.missingKeyID.rawValue, "missingKeyID")
        XCTAssertEqual(KeyItemCorruption.unparseableKeyID.rawValue, "unparseableKeyID")
    }
}
#endif
