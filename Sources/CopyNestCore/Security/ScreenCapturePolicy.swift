// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Decides whether capture-protected windows (the history panel, and any future
/// window holding clipboard contents) may appear in screenshots and recordings.
///
/// Release always excludes them (§6.5) and no flag can change that. Debug builds
/// only get an off-by-default opt-in so UI automation can screenshot the panel;
/// without it the panel is invisible to `screencapture` and you must read the
/// accessibility tree. Enable via any of the constants below (launch flag, env
/// var, or `defaults write ai.copynest.CopyNest <userDefaultsKey> -bool YES`).
public enum ScreenCapturePolicy {
    public static let userDefaultsKey = "CopyNestDebugAllowScreenCapture"
    public static let environmentKey = "COPYNEST_DEBUG_ALLOW_SCREEN_CAPTURE"
    public static let launchFlag = "--debug-allow-screen-capture"

    public static var allowsCaptureOfProtectedWindows: Bool {
        #if DEBUG
        return resolve(
            arguments: ProcessInfo.processInfo.arguments,
            environment: ProcessInfo.processInfo.environment,
            userDefaultsFlag: UserDefaults.standard.bool(forKey: userDefaultsKey)
        )
        #else
        return false  // release: protection is unconditional, no escape hatch
        #endif
    }

    /// Pure resolver, separate from `ProcessInfo`/`UserDefaults` so it unit-tests
    /// deterministically regardless of how the test process launched.
    static func resolve(arguments: [String], environment: [String: String], userDefaultsFlag: Bool) -> Bool {
        if userDefaultsFlag { return true }
        if arguments.contains(launchFlag) { return true }
        if let value = environment[environmentKey], isTruthy(value) { return true }
        return false
    }

    private static func isTruthy(_ value: String) -> Bool {
        ["1", "yes", "true", "y", "on"].contains(value.lowercased())
    }
}
