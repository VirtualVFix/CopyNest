// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Phase 8 placeholder. CloudKit-based E2EE sync wires through this service.
/// Implementation defers until the Mac↔Mac MVP (build order step 8 in §10 of the design plan).
public protocol CloudSyncService: Sendable {
    func enable(passphrase: String) async throws
    func disable() async throws
    func pushPending() async throws
    func pullRemote() async throws
}

public struct DisabledCloudSyncService: CloudSyncService {
    public init() {}
    public func enable(passphrase: String) async throws { throw SyncError.notImplemented }
    public func disable() async throws {}
    public func pushPending() async throws {}
    public func pullRemote() async throws {}
}

public enum SyncError: Error {
    case notImplemented
    case passphraseRequired
    case conflict
}
