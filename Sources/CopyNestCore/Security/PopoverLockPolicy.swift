// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

/// fix-10: the ONE lock predicate for the menu-bar popover's recent-clips feed. Any of
/// three facts locks it: a locked panel VM (panic / Lock Now), a pending re-auth
/// (`mustAuthenticateOnOpen`, set by a panic fired before the panel was ever built), or
/// `requireTouchIDOnOpen` itself. That third term is the raw setting, not a per-session
/// flag: there is no `hasAuthenticatedThisSession` anywhere in the app, and `openPanel`
/// re-locks the panel on EVERY open while the setting is on, so "satisfied" never carries
/// from one open to the next. AppDelegate is not constructible under `swift test` (the
/// window-server abort), so this predicate has to live here, pure, to be unit-tested at all.
public enum PopoverLockPolicy {
    public static func isLocked(vmIsLocked: Bool, mustAuthenticateOnOpen: Bool, requireTouchIDOnOpen: Bool) -> Bool {
        vmIsLocked || mustAuthenticateOnOpen || requireTouchIDOnOpen
    }

    /// The recent-clips fetch limit: 0 while locked (a cheap SQL `LIMIT 0`, zero decrypts
    /// since `HistoryQuery.recent` only decrypts rows it actually fetches), else the
    /// user's configured `AppSettings.menuRecentItemCount` unchanged.
    public static func recentFetchLimit(isLocked: Bool, configured: Int) -> Int {
        isLocked ? 0 : configured
    }
}
