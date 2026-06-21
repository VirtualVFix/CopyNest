// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The pure branching of the notice subsystem: "given the muted set, should this kind show?"
/// and "which menu-bar badge wins?". No I/O, no state, so the suppression and precedence logic
/// unit-tests without a live `NoticeCenter`.
public enum NoticeDecision {
    /// A suppressible kind shows only when it isn't in the muted set; a permission kind ALWAYS
    /// shows, even if its raw value somehow leaked into the set. The center's guard makes that
    /// leak impossible, but this stays correct regardless.
    public static func shouldPresent(kind: NoticeKind, suppressed: Set<String>) -> Bool {
        kind.isSuppressible ? !suppressed.contains(kind.rawValue) : true
    }

    /// The badge to show for a set of live notices: permission outranks advisory; nil if none.
    public static func badge(for notices: [UserNotice]) -> NoticeSeverity? {
        if notices.contains(where: { $0.severity == .permission }) { return .permission }
        if notices.contains(where: { $0.severity == .advisory }) { return .advisory }
        return nil
    }
}
