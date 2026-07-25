// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import CopyNestCore

/// fix-22: the ONE choke point every capture-protected window (the history panel, the menu-bar
/// popover, and any future window holding clipboard content) derives its `sharingType` from.
/// Never hard-code `.none` at a call site -- that would silently drop the debug-only
/// `ScreenCapturePolicy` opt-in UI automation needs to screenshot the panel. Release always
/// resolves to `.none` (§6.5); only a `#if DEBUG` opt-in can flip it to `.readOnly`.
public enum ScreenCaptureExclusion {
    public static var sharingType: NSWindow.SharingType {
        ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none
    }

    public static func apply(to window: NSWindow) {
        window.sharingType = sharingType
    }
}
#endif
