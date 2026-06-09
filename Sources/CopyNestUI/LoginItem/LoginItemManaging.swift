// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Seam over the OS login-item API so the reconcile logic in `LoginItemController`
/// is testable with a fake. The real call (`SMAppService.mainApp`) only works in a
/// signed .app bundle; under `swift test` it throws/no-ops, which the controller
/// must tolerate.
@MainActor
public protocol LoginItemManaging {
    /// True when the app is currently registered to launch at login. Reads OS state;
    /// must not throw (an unknown/unbundled state reads false).
    var isEnabled: Bool { get }
    func register() throws
    func unregister() throws
}

#if canImport(ServiceManagement)
import ServiceManagement
import OSLog

/// `SMAppService.mainApp` is available macOS 13+; the deployment floor is macOS 15,
/// so no `if #available` gate is needed (CLAUDE.md §5).
@MainActor
public struct SMAppServiceLoginItemManager: LoginItemManaging {
    // Subsystem = bundle id, category names the area. No clipboard content is ever
    // logged on this path (there is none); only registration outcomes.
    private static let log = Logger(subsystem: "ai.copynest.CopyNest", category: "login-item")

    public init() {}

    /// Anything other than `.enabled` (`.notRegistered`, `.notFound`,
    /// `.requiresApproval`) reads false. `.requiresApproval` reading false is
    /// deliberate: it means "not effectively launching," so the controller will
    /// re-attempt `register()`, which is the correct nudge.
    public var isEnabled: Bool {
        SMAppService.mainApp.status == .enabled
    }

    public func register() throws {
        try SMAppService.mainApp.register()
        Self.log.info("Login item registered.")
    }

    public func unregister() throws {
        try SMAppService.mainApp.unregister()
        Self.log.info("Login item unregistered.")
    }
}
#endif
