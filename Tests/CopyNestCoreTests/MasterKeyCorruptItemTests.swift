// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 section D: the truthful `corruptItem` error. A present item whose value/keyID does not parse
// throws `corruptItem(KeyItemCorruption)` carrying the FIELD-SHAPE name only (never bytes, never a
// length), and is never treated as absent (never mints). The old `keychainFailure(errSecSuccess)` /
// `keychain(errSecSuccess)` lie is gone; a real OS-error status still maps truthfully.
//
// References the not-yet-built `corruptItem` case + `KeyItemCorruption` (D) and the client-injecting
// store inits (E). Compile failure is the recorded red until the green step lands them. The fake
// represents an absent attribute as empty bytes; green's real client maps a nil keychain attribute
// the same way (this is the one shape assumption to reconcile at green time).

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

final class MasterKeyCorruptItemTests: XCTestCase {
    private var client: FakeKeychainItemClient!
    private var rawCoords: ItemCoordinates!
    private var wrappedCoords: ItemCoordinates!

    override func setUp() {
        super.setUp()
        client = FakeKeychainItemClient()
        let suffix = UUID().uuidString
        rawCoords = ItemCoordinates(service: "ai.copynest.test.raw.\(suffix)", account: "primary")
        wrappedCoords = ItemCoordinates(service: "ai.copynest.test.wrapped.\(suffix)", account: "primary")
    }

    private func softwareStore() -> KeychainMasterKeyStore {
        KeychainMasterKeyStore(client: client, coordinates: rawCoords)
    }

    private func seStore() -> SecureEnclaveMasterKeyStore {
        SecureEnclaveMasterKeyStore(client: client, wrap: FakeKeyWrap(),
                                    wrappedCoordinates: wrappedCoords, rawCoordinates: rawCoords)
    }

    /// Assert `store.loadOrCreate()` throws the expected `KeyItemCorruption`, whichever store enum it
    /// rides on, and that `errSecSuccess` never appears inside the thrown error.
    private func assertCorrupt(_ expected: KeyItemCorruption,
                               _ block: () throws -> Any,
                               file: StaticString = #filePath, line: UInt = #line) {
        do {
            _ = try block()
            XCTFail("expected corruptItem(\(expected)), got a value", file: file, line: line)
        } catch let KeychainMasterKeyStore.KeyError.corruptItem(corruption) {
            XCTAssertEqual(corruption, expected, file: file, line: line)
        } catch let SecureEnclaveWrapError.corruptItem(corruption) {
            XCTAssertEqual(corruption, expected, file: file, line: line)
        } catch let KeychainMasterKeyStore.KeyError.keychainFailure(status) {
            XCTFail("lying error: keychainFailure(\(status)) instead of corruptItem", file: file, line: line)
        } catch let SecureEnclaveWrapError.keychain(status) {
            XCTFail("lying error: keychain(\(status)) instead of corruptItem", file: file, line: line)
        } catch {
            XCTFail("expected corruptItem(\(expected)), got \(type(of: error))", file: file, line: line)
        }
    }

    // MARK: - 14. missing value data -> corruptItem(.missingValueData), both stores.

    func testMissingValueDataThrowsCorruptItem() {
        client.seed(KeyItemRecord(value: Data(), generic: MasterKeyFixture.keyIDGeneric), rawCoords, domain: .legacyFile)
        assertCorrupt(.missingValueData) { try self.softwareStore().loadOrCreate() }

        client = FakeKeychainItemClient()
        client.seed(KeyItemRecord(value: Data(), generic: MasterKeyFixture.keyIDGeneric), wrappedCoords, domain: .legacyFile)
        assertCorrupt(.missingValueData) { try self.seStore().loadOrCreate() }
    }

    // MARK: - 15. missing keyID -> corruptItem(.missingKeyID), both stores (finding 5). SECURITY PIN.

    func testMissingKeyIDAttrThrowsCorruptItem() {
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data()), rawCoords, domain: .legacyFile)
        assertCorrupt(.missingKeyID) { try self.softwareStore().loadOrCreate() }

        client = FakeKeychainItemClient()
        let blob = try! FakeKeyWrap().wrap(MasterKeyFixture.keyBytes)
        client.seed(KeyItemRecord(value: blob, generic: Data()), wrappedCoords, domain: .legacyFile)
        assertCorrupt(.missingKeyID) { try self.seStore().loadOrCreate() }
    }

    // MARK: - 16. unparseable keyID -> corruptItem(.unparseableKeyID).

    func testUnparseableKeyIDThrowsCorruptItem() {
        let garbage = Data([0x00, 0x01, 0x02, 0x03])
        client.seed(KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: garbage), rawCoords, domain: .legacyFile)
        assertCorrupt(.unparseableKeyID) { try self.softwareStore().loadOrCreate() }
    }

    // MARK: - 17. corrupt is never absent: item intact after the throw, nothing minted. SECURITY PIN.

    func testCorruptItemLeavesItemIntactAndMintsNothing() {
        let corrupt = KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: Data())
        client.seed(corrupt, rawCoords, domain: .legacyFile)

        assertCorrupt(.missingKeyID) { try self.softwareStore().loadOrCreate() }

        XCTAssertEqual(client.peek(rawCoords, domain: .legacyFile), corrupt, "the corrupt item is left byte-identical")
        XCTAssertTrue(client.addedServices.isEmpty, "a corrupt item must never be treated as absent and re-minted over")
    }

    // MARK: - 18. a corrupt wrapped item still routes to the SE store and surfaces corruptItem, not fresh.

    func testCorruptWrappedStillRoutesToSEStoreViaFactory() {
        let wrapped = MasterKeyStoreFactory.wrappedCoordinates
        client.seed(KeyItemRecord(value: Data(), generic: MasterKeyFixture.keyIDGeneric), wrapped, domain: .legacyFile)

        let store = MasterKeyStoreFactory.make(client: client, probe: { false }, wrap: FakeKeyWrap())
        XCTAssertTrue(store is SecureEnclaveMasterKeyStore, "presence counts a corrupt item as committed, not a fresh install")
        assertCorrupt(.missingValueData) { try store.loadOrCreate() }
        XCTAssertTrue(client.addedServices.isEmpty, "no fresh key minted over the corrupt committed item")
    }

    // MARK: - 19. the non-corrupt half keeps its truthful OS-status mapping.

    func testKeychainErrorStatusStillMapsToKeychainFailure() {
        client.scriptFetchStatus(errSecInteractionNotAllowed, rawCoords, domain: .legacyFile)
        client.scriptFetchStatus(errSecInteractionNotAllowed, rawCoords, domain: .dataProtection)

        XCTAssertThrowsError(try softwareStore().loadOrCreate()) { error in
            guard case KeychainMasterKeyStore.KeyError.keychainFailure(let status) = error else {
                return XCTFail("a real OS error must stay keychainFailure, got \(type(of: error))")
            }
            XCTAssertEqual(status, errSecInteractionNotAllowed, "a real OS-error status maps truthfully, not to corruptItem")
        }
    }
}
#endif
