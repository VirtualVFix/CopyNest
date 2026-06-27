// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The pure branching of the notice subsystem: "given the muted set, should this kind show?",
/// the surface slices (active / listed / inbox), and "which menu-bar badge wins?". No I/O, no
/// state, so suppression, the lifecycle slicing, and badge precedence all unit-test without a
/// live `NoticeCenter` or a view.
public enum NoticeDecision {
    /// A suppressible kind shows only when it isn't in the muted set; a permission kind ALWAYS
    /// shows, even if its raw value somehow leaked into the set. The center's guard makes that
    /// leak impossible, but this stays correct regardless.
    public static func shouldPresent(kind: NoticeKind, suppressed: Set<String>) -> Bool {
        kind.isSuppressible ? !suppressed.contains(kind.rawValue) : true
    }

    // MARK: Slices

    /// Just posted or re-triggered: what the badge reads.
    public static func active(_ entries: [NoticeEntry]) -> [UserNotice] {
        entries.filter { $0.state == .active }.map(\.notice)
    }

    /// Active ∪ Snoozed: the menu row + history banner slice.
    public static func listed(_ entries: [NoticeEntry]) -> [UserNotice] {
        entries.filter { $0.state == .active || $0.state == .snoozed }.map(\.notice)
    }

    /// Active ∪ Snoozed ∪ Closed-this-session: the popover inbox slice (entries, so ui-18 can
    /// style snoozed/closed differently). These three states are exactly the live store.
    public static func inbox(_ entries: [NoticeEntry]) -> [NoticeEntry] {
        entries
    }

    // MARK: Badge (Active only)

    /// The badge severity: ACTIVE entries only, permission outranks advisory, nil if none. THE
    /// badge-source change: a snoozed/closed notice no longer lights the menu-bar icon.
    public static func badge(for entries: [NoticeEntry]) -> NoticeSeverity? {
        badge(forActive: active(entries))
    }

    /// The precedence-only helper (what the old `badge(for:)` did), retained so the precedence
    /// test has a direct target and the Active filtering stays a separate concern.
    public static func badge(forActive notices: [UserNotice]) -> NoticeSeverity? {
        if notices.contains(where: { $0.severity == .permission }) { return .permission }
        if notices.contains(where: { $0.severity == .advisory }) { return .advisory }
        return nil
    }

    /// The single Active notice that wins the badge (permission-first, latest), or nil.
    public static func badgeNotice(for entries: [NoticeEntry]) -> UserNotice? {
        precedenceWinner(active(entries))
    }

    /// The single Listed notice the interim banner/card shows (permission-first, latest).
    public static func badgeNotice(forListed entries: [NoticeEntry]) -> UserNotice? {
        precedenceWinner(listed(entries))
    }

    private static func precedenceWinner(_ notices: [UserNotice]) -> UserNotice? {
        notices.last(where: { $0.severity == .permission }) ?? notices.last
    }
}
