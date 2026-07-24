// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

// fix-20 coverage (thin spot 6): the full truth table for KeychainGuard.isForbiddenTestConstruction.
// It returns true only when BOTH the process is under XCTest (either env marker) AND the identifiers
// are one of the production coordinate pairs (service AND account). Every other combination is allowed:
// `make run` (DEBUG but not XCTest) and any test-scoped identifier construct freely. The precedence
// test already pins three basic cells; this fills the table (the second env key, the wrapped production
// coordinate, the account-must-also-match rule, and the empty-identifier edge).

#if canImport(Security)
import XCTest
import Security
@testable import CopyNestCore

final class KeychainGuardTruthTableTests: XCTestCase {
    private var prodRaw: ItemCoordinates { MasterKeyStoreFactory.productionRawCoordinates }
    private var prodWrapped: ItemCoordinates { MasterKeyStoreFactory.productionWrappedCoordinates }

    private let byConfigPath = ["XCTestConfigurationFilePath": "/tmp/x.xctestconfiguration"]
    private let byBundlePath = ["XCTestBundlePath": "/tmp/x.xctest"]
    private let notUnderXCTest = ["HOME": "/Users/dev"]   // a `make run`-shaped environment: no XCTest marker
    private let noEnv: [String: String] = [:]

    private func forbidden(_ c: ItemCoordinates, _ env: [String: String]) -> Bool {
        KeychainGuard.isForbiddenTestConstruction(service: c.service, account: c.account, environment: env)
    }

    // MARK: - forbidden: a production coordinate under XCTest (either env marker).

    func testProductionRawUnderXCTestConfigPathIsForbidden() {
        XCTAssertTrue(forbidden(prodRaw, byConfigPath))
    }

    func testProductionRawUnderXCTestBundlePathIsForbidden() {
        // The second recognised XCTest marker (some runners set only this one).
        XCTAssertTrue(forbidden(prodRaw, byBundlePath))
    }

    func testProductionWrappedUnderXCTestIsForbidden() {
        // The wrapped production coordinate is guarded too, not just the raw one.
        XCTAssertTrue(forbidden(prodWrapped, byConfigPath))
    }

    // MARK: - allowed: right service, wrong account.

    func testProductionServiceWithWrongAccountUnderXCTestIsAllowed() {
        let wrongAccount = ItemCoordinates(service: prodRaw.service, account: "not-\(prodRaw.account)")
        XCTAssertFalse(forbidden(wrongAccount, byConfigPath), "the account must ALSO match a production pair")
    }

    // MARK: - allowed: not under XCTest, whatever the identifiers.

    func testProductionRawOutsideXCTestIsAllowed() {
        XCTAssertFalse(forbidden(prodRaw, notUnderXCTest), "`make run` uses production identifiers freely")
    }

    func testProductionRawWithNoEnvironmentIsAllowed() {
        XCTAssertFalse(forbidden(prodRaw, noEnv))
    }

    // MARK: - allowed: a test-scoped identifier under XCTest.

    func testTestScopedServiceUnderXCTestIsAllowed() {
        let scoped = ItemCoordinates(service: "ai.copynest.test.raw.\(UUID().uuidString)", account: prodRaw.account)
        XCTAssertFalse(forbidden(scoped, byConfigPath))
    }

    // MARK: - edge: empty identifiers are never a production pair.

    func testEmptyIdentifiersUnderXCTestAreAllowed() {
        XCTAssertFalse(forbidden(ItemCoordinates(service: "", account: ""), byConfigPath))
    }
}
#endif
