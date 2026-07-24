// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

/// Finding 5 (fix-20 D), pinned against the CURRENT public API so it RUNS and FAILS today.
///
/// A present item whose `kSecAttrGeneric` keyID is missing or unparseable currently throws
/// `keychainFailure(errSecSuccess)` / `keychain(errSecSuccess)` — a lying error: the read actually
/// SUCCEEDED (`errSecSuccess`), only the keyID parse failed, yet the error claims an OS status of
/// "no error". These tests assert the weaker, forever-true half of the fix: `errSecSuccess` must
/// never ride inside a thrown error. Red today (the store throws exactly that); green once D routes
/// the parse failure to the dedicated `corruptItem` case. The full `corruptItem(.missingKeyID)`
/// assertion lives in MasterKeyCorruptItemTests (fake-client, new API); this file is the runnable-now
/// evidence for the same finding and stays valid after D lands.
///
/// A corrupt item is committed state: the store must also never treat it as absent and mint over
/// history, so each case additionally pins that no key was written to either coordinate.
final class MasterKeyLyingErrorTests: XCTestCase {
    private let account = "primary"
    private var rawService = ""
    private var wrappedService = ""

    override func setUp() {
        super.setUp()
        let suffix = UUID().uuidString
        rawService = "ai.copynest.test.raw.\(suffix)"
        wrappedService = "ai.copynest.test.wrapped.\(suffix)"
    }

    override func tearDown() {
        deleteGenericPassword(service: rawService, account: account)
        deleteGenericPassword(service: wrappedService, account: account)
        super.tearDown()
    }

    // MARK: - KeychainMasterKeyStore (raw item)

    func testKeychainStoreMissingKeyIDIsNeverLabeledErrSecSuccess() {
        // Present raw item, valid value bytes, but the keyID attribute is absent entirely.
        writeCorruptGenericPassword(service: rawService, account: account, value: Data(count: 32), generic: nil)
        let store = KeychainMasterKeyStore(service: rawService, account: account)

        do {
            _ = try store.loadOrCreate()
            XCTFail("a present-but-corrupt raw item must fail loud, not load")
        } catch let KeychainMasterKeyStore.KeyError.keychainFailure(status) {
            XCTAssertNotEqual(status, errSecSuccess,
                "corrupt item surfaced as keychainFailure(errSecSuccess); errSecSuccess must never ride inside a thrown error")
        } catch {
            // Any other error (e.g. the future corruptItem) is acceptable.
        }
        // Corrupt is never absent: nothing new minted over the corrupt item.
        XCTAssertNotNil(readGenericPassword(service: rawService, account: account))
    }

    func testKeychainStoreUnparseableKeyIDIsNeverLabeledErrSecSuccess() {
        // Present raw item whose keyID bytes are not a UUID string.
        writeCorruptGenericPassword(service: rawService, account: account,
                                    value: Data(count: 32), generic: Data([0x00, 0x01, 0x02, 0x03]))
        let store = KeychainMasterKeyStore(service: rawService, account: account)

        do {
            _ = try store.loadOrCreate()
            XCTFail("a present-but-corrupt raw item must fail loud, not load")
        } catch let KeychainMasterKeyStore.KeyError.keychainFailure(status) {
            XCTAssertNotEqual(status, errSecSuccess,
                "corrupt item surfaced as keychainFailure(errSecSuccess); errSecSuccess must never ride inside a thrown error")
        } catch {
            // Any other error (e.g. the future corruptItem) is acceptable.
        }
        XCTAssertNotNil(readGenericPassword(service: rawService, account: account))
    }

    // MARK: - SecureEnclaveMasterKeyStore (wrapped item)

    func testSecureEnclaveStoreMissingKeyIDIsNeverLabeledErrSecSuccess() {
        // A committed wrapped item whose keyID attribute is absent. Reached before any unwrap.
        writeCorruptGenericPassword(service: wrappedService, account: account, value: Data(count: 113), generic: nil)
        let store = SecureEnclaveMasterKeyStore(
            wrap: FakeKeyWrap(),
            wrappedService: wrappedService,
            account: account,
            legacy: KeychainMasterKeyStore(service: rawService, account: account)
        )

        do {
            _ = try store.loadOrCreate()
            XCTFail("a present-but-corrupt wrapped item must fail loud, not load")
        } catch let SecureEnclaveWrapError.keychain(status) {
            XCTAssertNotEqual(status, errSecSuccess,
                "corrupt wrapped item surfaced as keychain(errSecSuccess); errSecSuccess must never ride inside a thrown error")
        } catch {
            // Any other error (e.g. the future corruptItem) is acceptable.
        }
        // Never treated as absent: no raw key minted, the wrapped item is left in place.
        XCTAssertNil(readGenericPassword(service: rawService, account: account))
        XCTAssertNotNil(readGenericPassword(service: wrappedService, account: account))
    }
}
#endif
