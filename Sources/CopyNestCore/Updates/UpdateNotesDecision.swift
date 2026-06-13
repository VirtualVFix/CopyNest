// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Numeric, dotted version compare for CFBundleShortVersionString values ("1.0", "1.0.1",
/// "1.2"). Splits on ".", parses each component as Int (non-numeric or missing -> 0), and
/// zero-pads the shorter side, so "1.0" == "1.0.0" < "1.0.1" < "1.2". No pre-release tags
/// (the bundle string never carries them). Pure; the edge cases are unit-tested directly.
public enum Version {
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let lhs = components(a), rhs = components(b)
        for i in 0..<max(lhs.count, rhs.count) {
            let l = i < lhs.count ? lhs[i] : 0
            let r = i < rhs.count ? rhs[i] : 0
            if l != r { return l < r ? .orderedAscending : .orderedDescending }
        }
        return .orderedSame
    }

    private static func components(_ v: String) -> [Int] {
        v.split(separator: ".").map { Int($0) ?? 0 }
    }
}

/// The pure update-notes core: from the version state + the launch preference + whether the
/// current version even has notes, decide whether to auto-show, whether to badge, and whether
/// to silently advance the stored marker. No I/O; the app performs the side effects.
public enum UpdateNotesDecision {
    public struct Outcome: Equatable {
        /// Pop the What's New window now (launch auto-show).
        public let autoShow: Bool
        /// Light the menu-bar sparkle + show the What's New menu entry.
        public let badge: Bool
        /// Write lastSeenVersion = current WITHOUT showing anything (fresh install, or an
        /// advance to a version that has no notes): advance the marker so we don't re-check.
        public let storeSilently: Bool
    }

    public static func evaluate(
        currentVersion: String,
        lastSeenVersion: String?,
        showUpdateNotesOnLaunch: Bool,
        hasNotesForCurrent: Bool
    ) -> Outcome {
        // Fresh install: onboarding greets the user, not a changelog. Silently set the marker
        // so the FIRST real advance later is the first one that pops.
        guard let lastSeen = lastSeenVersion else {
            return Outcome(autoShow: false, badge: false, storeSilently: true)
        }
        switch Version.compare(currentVersion, lastSeen) {
        case .orderedDescending:
            guard hasNotesForCurrent else {
                // Advanced, but this version has no notes entry: don't show an empty What's
                // New; advance the marker so we stop re-checking it.
                return Outcome(autoShow: false, badge: false, storeSilently: true)
            }
            // The flag gates ONLY the auto-popup; the badge + menu entry persist until viewed.
            return Outcome(autoShow: showUpdateNotesOnLaunch, badge: true, storeSilently: false)
        case .orderedSame, .orderedAscending:
            // Equal: already seen. Downgrade/rollback: don't pop a version they saw a newer
            // one of, and don't rewrite the marker downward (keep the high-water mark).
            return Outcome(autoShow: false, badge: false, storeSilently: false)
        }
    }
}
