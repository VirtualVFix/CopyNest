// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import CopyNestCore

/// The settings-facing category labels + the checklist's enabled-state, shared by the General-tab
/// capture-animation checklist, the Security-tab TTL list, and the Sync-tab list so the same names
/// aren't typed three times (ui-14). Pure; unit-tested. The panel's `CategoryFilter` keeps its own
/// wording ("Secrets", "Personal") on purpose, so it stays separate.
enum CaptureAnimationCategoryList {
    /// The nine categories in checklist display order (`PrimaryType.allCases` order).
    static let categories: [PrimaryType] = PrimaryType.allCases

    static func settingsLabel(for type: PrimaryType) -> String {
        switch type {
        case .text:         return "Text"
        case .link:         return "Links"
        case .image:        return "Images"
        case .file:         return "Files"
        case .color:        return "Colors"
        case .code:         return "Code"
        case .credential:   return "Credentials"
        case .personalInfo: return "Personal Info"
        case .other:        return "Other"
        }
    }

    /// The per-category controls are interactive only while the master animation is on; greyed
    /// otherwise (ui-14 decision 5). The single home of the "disabled when master off" rule, so the
    /// view's `.disabled(...)` reads a tested predicate rather than owning the logic.
    static func controlsEnabled(_ settings: AppSettings) -> Bool { settings.captureAnimationEnabled }
}
