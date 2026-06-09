// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import OSLog

/// Reconciles the desired "launch at login" flag against the OS login-item state.
/// Pure decision logic over a `LoginItemManaging`; tolerates a throwing manager
/// (unbundled/unsigned `swift test`, or a denied/managed login item) without
/// crashing. Unit-tested with a fake manager in CopyNestUITests.
@MainActor
public struct LoginItemController {
    private let manager: LoginItemManaging
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "login-item")

    public init(manager: LoginItemManaging) {
        self.manager = manager
    }

    /// The current OS login-item state. Settings don't persist across launches yet,
    /// so this registration is the durable record of the user's choice; callers read
    /// it at launch to hydrate the toggle rather than forcing a default onto the OS.
    public var isEnabled: Bool { manager.isEnabled }

    /// Make the OS state match `enabled`. Idempotent: if already in the desired
    /// state, does nothing. Returns whether the resulting state matches the intent
    /// (false when a throw left it unchanged), so callers/tests can assert the
    /// outcome without inspecting OS internals.
    @discardableResult
    public func reconcile(enabled: Bool) -> Bool {
        let already = manager.isEnabled
        if enabled == already { return true }
        do {
            if enabled { try manager.register() } else { try manager.unregister() }
            return true
        } catch {
            // Expected when unbundled/unsigned (swift test, `make run`) or when the
            // item is user-denied/MDM-managed. No clip content is involved; log the
            // outcome and carry on — never crash the app over a login item.
            Self.log.error("Login-item reconcile(enabled: \(enabled, privacy: .public)) failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }
}
