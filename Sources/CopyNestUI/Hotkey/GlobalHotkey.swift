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

    /// ⌃⌥⌘L, user-rebindable in Settings. System-wide: panic must work while the
    /// panel is closed and CopyNest is not frontmost.
    static let panicLock = Self("panicLock", default: .init(.l, modifiers: [.control, .option, .command]))
}

/// Lives in CopyNestUI because that's where the KeyboardShortcuts dependency is;
/// the app layer calls `registerShowHistory` with its open-panel action.
@MainActor
public enum GlobalHotkey {
    /// Call once at launch. `assumeIsolated` is safe: KeyboardShortcuts fires on main.
    public static func registerShowHistory(_ handler: @escaping @MainActor () -> Void) {
        register(.showHistory, handler)
    }

    /// Call once at launch. The panic / Lock Now action, fired even with the panel
    /// closed (the point of a panic key).
    public static func registerPanicLock(_ handler: @escaping @MainActor () -> Void) {
        register(.panicLock, handler)
    }

    private static func register(
        _ name: KeyboardShortcuts.Name, _ handler: @escaping @MainActor () -> Void
    ) {
        KeyboardShortcuts.onKeyDown(for: name) {
            MainActor.assumeIsolated { handler() }
        }
    }
}
#endif
