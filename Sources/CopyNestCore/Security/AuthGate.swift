// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// User-presence gate for the locked panel, the credential reveal, and the gated
/// credential paste. One async question: is the person at the keyboard the owner?
/// Implementations must never cache an answer; every call is a fresh check.
public protocol AuthGating: Sendable {
    /// `reason` completes the system sheet's sentence ("CopyNest is trying to ...").
    /// Returns true only on a fresh successful authentication. Cancel, failure, and
    /// unavailability all return false; callers fail closed.
    func authenticate(reason: String) async -> Bool
}

#if canImport(LocalAuthentication)
/// LAContext-backed gate. Policy is deviceOwnerAuthentication: Touch ID (or Apple
/// Watch) with the user's login password as the system-provided fallback, matching
/// ux #9 / ui-design.md §9 ("or type your Mac password"). The biometrics-only
/// policy would dead-end Macs without Touch ID and closed-lid MacBooks.
/// A FRESH context per call: LAContext caches successful grants
/// (touchIDAuthenticationAllowableReuseDuration), and a reused context would let a
/// reveal ride a minutes-old unlock. No entitlement on macOS; no usage string
/// (NSFaceIDUsageDescription is iOS-only).
public struct SystemAuthGate: AuthGating {
    public init() {}

    public func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                    localizedReason: reason)
        } catch {
            return false // LAError (userCancel, no password set, ...) = not authenticated
        }
    }
}
#endif
