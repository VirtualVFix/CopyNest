// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 section E, test 32: the ONE test allowed to touch a real keychain. It proves the real
// `SecItem*` wrapper (`SystemKeychainItemClient`) round-trips a record's value + keyID bytes against
// the legacy file keychain, under a UUID-suffixed service, deleted in teardown. Every other H test
// runs on the in-memory fake. The section E guard makes the production identifiers unconstructible
// here, so this can only ever point at a throwaway test service.
//
// References the not-yet-built `SystemKeychainItemClient` + section E value types, so the compile
// failure is the recorded red until the green step lands them.

#if canImport(Security)
import XCTest
import Security
@testable import CopyNestCore

final class KeychainClientIntegrationTests: XCTestCase {
    private var coords: ItemCoordinates!
    private let client = SystemKeychainItemClient()

    override func setUp() {
        super.setUp()
        coords = ItemCoordinates(service: "ai.copynest.test.integration.\(UUID().uuidString)", account: "primary")
    }

    override func tearDown() {
        try? client.delete(coords, domain: .legacyFile)
        super.tearDown()
    }

    func testRealClientRoundTripsItemWithAttributes() throws {
        let record = KeyItemRecord(value: MasterKeyFixture.keyBytes, generic: MasterKeyFixture.keyIDGeneric)

        XCTAssertEqual(client.presence(coords, domain: .legacyFile), .absent)
        try client.add(record, coords, domain: .legacyFile)
        XCTAssertEqual(client.presence(coords, domain: .legacyFile), .present)

        let fetched = try XCTUnwrap(client.fetch(coords, domain: .legacyFile))
        XCTAssertEqual(fetched.value, MasterKeyFixture.keyBytes, "value bytes round-trip")
        XCTAssertEqual(fetched.generic, MasterKeyFixture.keyIDGeneric, "keyID bytes round-trip")

        try client.delete(coords, domain: .legacyFile)
        XCTAssertEqual(client.presence(coords, domain: .legacyFile), .absent)
    }
}
#endif
