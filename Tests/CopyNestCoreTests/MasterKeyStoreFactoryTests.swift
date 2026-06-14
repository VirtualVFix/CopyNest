// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

/// Factory selection (forced via the internal `make(isAvailable:)`, so the result never depends on the
/// test host's hardware) plus the keyID/AAD-continuity cross-check at the factory boundary: a key run
/// through a wrap -> store -> unwrap cycle still opens a `CryptoBox` payload sealed under the original
/// keyID. Headless: the wrap is the deterministic `FakeKeyWrap`, the store uses UUID-suffixed Keychain
/// identifiers, and a `tearDown` deletes them.
final class MasterKeyStoreFactoryTests: XCTestCase {
    private var wrappedService = ""
    private var account = ""

    override func setUp() {
        super.setUp()
        wrappedService = "ai.copynest.test.wrapped.\(UUID().uuidString)"
        account = "primary"
    }

    override func tearDown() {
        deleteGenericPassword(service: wrappedService, account: account)
        super.tearDown()
    }

    // MARK: - 1. selection

    func testFactorySelectsSEWhenAvailableSoftwareOtherwise() {
        XCTAssertTrue(MasterKeyStoreFactory.make(isAvailable: true) is SecureEnclaveMasterKeyStore)
        XCTAssertTrue(MasterKeyStoreFactory.make(isAvailable: false) is KeychainMasterKeyStore)
    }

    // MARK: - 2. keyID/AAD continuity across the wrap boundary

    func testCryptoBoxOpensPayloadAfterWrapUnwrapPreservesKeyID() throws {
        let wrap = FakeKeyWrap()
        let store = SecureEnclaveMasterKeyStore(
            wrap: wrap,
            wrappedService: wrappedService,
            account: account,
            legacy: KeychainMasterKeyStore(service: "ai.copynest.test.raw.\(UUID().uuidString)", account: account)
        )

        // Mint + wrap + store the master key.
        let (key, keyID) = try store.loadOrCreate()
        let aad = Data("item-id|public.png".utf8)
        let sealed = try CryptoBox(key: key, keyID: keyID).seal(Data("payload".utf8), aad: aad)

        // Reopen the store: this unwraps the stored blob back to the same key + keyID.
        let reopened = SecureEnclaveMasterKeyStore(
            wrap: wrap,
            wrappedService: wrappedService,
            account: account
        )
        let (unwrappedKey, unwrappedID) = try reopened.loadOrCreate()
        XCTAssertEqual(unwrappedID, keyID)

        // The rebuilt CryptoBox opens the payload — keyID (and therefore the AAD binding) survived.
        let opened = try CryptoBox(key: unwrappedKey, keyID: unwrappedID).open(sealed, aad: aad)
        XCTAssertEqual(opened, Data("payload".utf8))
    }
}
#endif
