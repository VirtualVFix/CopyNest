// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(Security)
import XCTest
import Security
import CryptoKit
@testable import CopyNestCore

/// Factory selection (forced via `make(client:probe:wrap:)` against the in-memory fake, so the result
/// never depends on the test host's hardware OR touches the real Keychain -- fix-20 audit MEDIUM 3
/// closed the bypass where a real `SystemKeychainItemClient` at production coordinates under XCTest
/// went unguarded; `make(isAvailable:)` routed through exactly that bypass and is gone) plus the
/// keyID/AAD-continuity cross-check at the factory boundary: a key run through a wrap -> store -> unwrap
/// cycle still opens a `CryptoBox` payload sealed under the original keyID. Headless: the wrap is the
/// deterministic `FakeKeyWrap`, the store uses UUID-suffixed Keychain identifiers, and a `tearDown`
/// deletes them.
final class MasterKeyStoreFactoryTests: XCTestCase {
    private var wrappedService = ""
    private var rawService = ""
    private var account = ""

    override func setUp() {
        super.setUp()
        let suffix = UUID().uuidString
        wrappedService = "ai.copynest.test.wrapped.\(suffix)"
        rawService = "ai.copynest.test.raw.\(suffix)"
        account = "primary"
    }

    override func tearDown() {
        deleteGenericPassword(service: wrappedService, account: account)
        deleteGenericPassword(service: rawService, account: account)
        super.tearDown()
    }

    // MARK: - 1. selection

    func testFactorySelectsSEWhenAvailableSoftwareOtherwise() {
        // The genuinely-fresh cell (both W and R absent): the probe is the sole decision input, forced
        // through the fake client rather than the real Secure-Enclave capability probe.
        XCTAssertTrue(MasterKeyStoreFactory.make(client: FakeKeychainItemClient(), probe: { true }, wrap: FakeKeyWrap())
                      is SecureEnclaveMasterKeyStore)
        XCTAssertTrue(MasterKeyStoreFactory.make(client: FakeKeychainItemClient(), probe: { false }, wrap: FakeKeyWrap())
                      is KeychainMasterKeyStore)
    }

    // MARK: - 2. keyID/AAD continuity across the wrap boundary

    func testCryptoBoxOpensPayloadAfterWrapUnwrapPreservesKeyID() throws {
        let wrap = FakeKeyWrap()
        let store = SecureEnclaveMasterKeyStore(
            wrap: wrap,
            wrappedService: wrappedService,
            account: account,
            legacy: KeychainMasterKeyStore(service: rawService, account: account)
        )

        // Mint + wrap + store the master key.
        let (key, keyID) = try store.loadOrCreate()
        let aad = Data("item-id|public.png".utf8)
        let sealed = try CryptoBox(key: key, keyID: keyID).seal(Data("payload".utf8), aad: aad)

        // Reopen the store: this unwraps the stored blob back to the same key + keyID.
        // The reopen MUST carry the same test-scoped `legacy` service; its steady-state
        // `rawEngine.cleanupAcrossBothDomains()` call would otherwise run against the production
        // ai.copynest.MasterKey/primary item on the developer's real keychain (finding 3).
        let reopened = SecureEnclaveMasterKeyStore(
            wrap: wrap,
            wrappedService: wrappedService,
            account: account,
            legacy: KeychainMasterKeyStore(service: rawService, account: account)
        )
        let (unwrappedKey, unwrappedID) = try reopened.loadOrCreate()
        XCTAssertEqual(unwrappedID, keyID)

        // The rebuilt CryptoBox opens the payload — keyID (and therefore the AAD binding) survived.
        let opened = try CryptoBox(key: unwrappedKey, keyID: unwrappedID).open(sealed, aad: aad)
        XCTAssertEqual(opened, Data("payload".utf8))
    }
}
#endif
