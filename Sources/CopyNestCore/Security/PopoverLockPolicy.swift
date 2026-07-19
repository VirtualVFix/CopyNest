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

    /// The recent-clips fetch limit: 0 while locked, OR while the popover isn't VISIBLE (a
    /// cheap SQL `LIMIT 0`, zero decrypts since `HistoryQuery.recent` only decrypts rows it
    /// actually fetches), else the user's configured `AppSettings.menuRecentItemCount`,
    /// floored at 0. fix-11 D9: before this, every capture re-fed decrypted previews into the
    /// popover model whether or not anyone was looking at it, making a close-only wipe
    /// theater -- a closed popover kept the data, just not the view. Locked always wins over
    /// visible (a locked-but-somehow-visible popover still fetches nothing).
    ///
    /// fix-11 review MINOR 5: `max(0, configured)` is a defensive floor, not the primary guard --
    /// the real protection against an out-of-range `menuRecentItemCount` is `AppSettings`'s decode
    /// clamp (`menuRecentItemRange`, 0...25), the only production source of `configured`. It earns
    /// its place anyway: SQLite treats a negative `LIMIT` as UNLIMITED (not zero, not an error), so
    /// a raw negative reaching `HistoryQuery.recent`'s `LIMIT ?` unclamped would fetch every row,
    /// not none. This floor means a future caller that skips the Settings clamp still can't turn a
    /// negative `configured` into an unbounded decrypt.
    public static func recentFetchLimit(isLocked: Bool, popoverVisible: Bool, configured: Int) -> Int {
        (isLocked || !popoverVisible) ? 0 : max(0, configured)
    }
}
