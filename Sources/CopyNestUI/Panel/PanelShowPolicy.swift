// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import CopyNestCore

/// One step the app performs when ⌥⌘V / the menu asks to show the panel. The app maps
/// each step to a window/coordinator action; the steps themselves carry no AppKit, so the
/// decision is a pure function the tests can lock.
public enum PanelShowStep: Equatable, Sendable {
    /// Snapshot the frontmost app as the paste target. Done on EVERY show so a paste
    /// lands in whatever app the user was just in, not the one focused at first open.
    case rememberPasteTarget
    /// Build (or re-derive + re-show) the panel from closed.
    case openFromClosed
    /// Strip → full expansion (the second ⌥⌘V while the strip is up).
    case expandToFull
    /// Re-raise the existing window so it comes to front and takes key.
    case raise
}

/// The ⌥⌘V / menu matrix as a pure function. ⌥⌘V means "show me my clipboard", so it never
/// closes a visible panel: a visible strip expands to full, a visible full re-raises. Every
/// branch re-targets the paste first. See `AppDelegate.showOrToggleStrip`.
public enum PanelShowPolicy {
    public static func steps(isVisible: Bool, mode: PanelDisplayMode) -> [PanelShowStep] {
        guard isVisible else { return [.rememberPasteTarget, .openFromClosed] }
        switch mode {
        case .strip: return [.rememberPasteTarget, .expandToFull, .raise]
        case .full: return [.rememberPasteTarget, .raise]
        }
    }
}

/// Maps an arrow key to a selection step, matched to the layout's axis: ↑/↓ navigate the
/// vertical full list; ←/→ navigate the horizontal quick strip. Returns nil for a key that
/// isn't the navigation axis of the current mode, so it falls through to default handling.
/// Pure → unit-tested without driving the key monitor. (Virtual keycodes: ←123 →124 ↓125 ↑126.)
public enum ArrowNavigation {
    public static func selectionOffset(keyCode: UInt16, mode: PanelDisplayMode) -> Int? {
        switch (mode, keyCode) {
        case (.full, 126): return -1   // ↑
        case (.full, 125): return 1    // ↓
        case (.strip, 123): return -1  // ←
        case (.strip, 124): return 1   // →
        default: return nil
        }
    }
}
