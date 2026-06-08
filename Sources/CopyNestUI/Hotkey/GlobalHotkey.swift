// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import KeyboardShortcuts

public extension KeyboardShortcuts.Name {
    /// ⌥⌘V, user-rebindable in Settings. Binding persists via KeyboardShortcuts.
    static let showHistory = Self("showHistory", default: .init(.v, modifiers: [.option, .command]))
}

/// Lives in CopyNestUI because that's where the KeyboardShortcuts dependency is;
/// the app layer calls `registerShowHistory` with its open-panel action.
@MainActor
public enum GlobalHotkey {
    /// Call once at launch. `assumeIsolated` is safe: KeyboardShortcuts fires on main.
    public static func registerShowHistory(_ handler: @escaping @MainActor () -> Void) {
        KeyboardShortcuts.onKeyDown(for: .showHistory) {
            MainActor.assumeIsolated { handler() }
        }
    }
}
#endif
