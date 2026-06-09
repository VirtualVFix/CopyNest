// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
@testable import CopyNestUI

/// In-memory stand-in for the OS login-item API. Lets the controller's reconcile
/// logic be exercised without a signed .app bundle (the real SMAppService no-ops
/// or throws under `swift test`). Counts register/unregister calls and can be told
/// to throw so the controller's "tolerate a throwing manager" path is covered.
@MainActor
final class FakeLoginItemManager: LoginItemManaging {
    private(set) var enabled: Bool
    private(set) var registerCalls = 0
    private(set) var unregisterCalls = 0
    var throwOnRegister = false
    var throwOnUnregister = false

    struct ManagerError: Error {}

    init(enabled: Bool = false) {
        self.enabled = enabled
    }

    var isEnabled: Bool { enabled }

    func register() throws {
        registerCalls += 1
        if throwOnRegister { throw ManagerError() }
        enabled = true
    }

    func unregister() throws {
        unregisterCalls += 1
        if throwOnUnregister { throw ManagerError() }
        enabled = false
    }
}

@MainActor
final class LoginItemControllerTests: XCTestCase {
    func testReconcileEnablesWhenCurrentlyDisabled() {
        let manager = FakeLoginItemManager(enabled: false)
        let controller = LoginItemController(manager: manager)

        let result = controller.reconcile(enabled: true)

        XCTAssertTrue(result)
        XCTAssertEqual(manager.registerCalls, 1)
        XCTAssertEqual(manager.unregisterCalls, 0)
        XCTAssertTrue(manager.isEnabled)
    }

    func testReconcileDisablesWhenCurrentlyEnabled() {
        let manager = FakeLoginItemManager(enabled: true)
        let controller = LoginItemController(manager: manager)

        let result = controller.reconcile(enabled: false)

        XCTAssertTrue(result)
        XCTAssertEqual(manager.unregisterCalls, 1)
        XCTAssertEqual(manager.registerCalls, 0)
        XCTAssertFalse(manager.isEnabled)
    }

    func testReconcileEnabledWhenAlreadyEnabledIsNoOp() {
        let manager = FakeLoginItemManager(enabled: true)
        let controller = LoginItemController(manager: manager)

        let result = controller.reconcile(enabled: true)

        XCTAssertTrue(result)
        XCTAssertEqual(manager.registerCalls, 0)
        XCTAssertEqual(manager.unregisterCalls, 0)
        XCTAssertTrue(manager.isEnabled)
    }

    func testReconcileDisabledWhenAlreadyDisabledIsNoOp() {
        let manager = FakeLoginItemManager(enabled: false)
        let controller = LoginItemController(manager: manager)

        let result = controller.reconcile(enabled: false)

        XCTAssertTrue(result)
        XCTAssertEqual(manager.registerCalls, 0)
        XCTAssertEqual(manager.unregisterCalls, 0)
        XCTAssertFalse(manager.isEnabled)
    }

    func testReconcileToleratesThrowingManagerAndReportsFailure() {
        let manager = FakeLoginItemManager(enabled: false)
        manager.throwOnRegister = true
        let controller = LoginItemController(manager: manager)

        // Per the contract: it catches the throw, never crashes, and returns false
        // so callers can see the OS state did not move to the desired value.
        let result = controller.reconcile(enabled: true)

        XCTAssertFalse(result)
        XCTAssertEqual(manager.registerCalls, 1)
        XCTAssertFalse(manager.isEnabled)
    }

    // The launch path hydrates the settings toggle from this value instead of
    // forcing a default onto the OS, so the passthrough must mirror the manager.
    func testIsEnabledReflectsManagerState() {
        XCTAssertFalse(LoginItemController(manager: FakeLoginItemManager(enabled: false)).isEnabled)
        XCTAssertTrue(LoginItemController(manager: FakeLoginItemManager(enabled: true)).isEnabled)
    }
}
#endif
