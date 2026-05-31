// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(ApplicationServices)
import Foundation
import ApplicationServices

public enum AccessibilityPermission {
    public static var isGranted: Bool {
        AXIsProcessTrusted()
    }

    @discardableResult
    public static func prompt() -> Bool {
        // kAXTrustedCheckOptionPrompt is imported as a mutable global var, which
        // trips Swift 6 concurrency checking. Its value is the stable documented
        // string "AXTrustedCheckOptionPrompt".
        let key = "AXTrustedCheckOptionPrompt"
        return AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}
#endif
