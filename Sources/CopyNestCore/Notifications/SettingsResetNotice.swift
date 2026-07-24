// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// fix-17: pure mapping from a settings-decode fallback report to what the app should do about it
/// -- at most ONE notice plus ONE metadata-only log line, never one per fallen-back field. Kept as
/// a pure function (no `NoticeCenter`, no `AppLog`) so the "post nothing on a clean or cosmetic-only
/// load, post exactly one on a security-relevant fallback" decision is unit-tested without building
/// the app; `AppDelegate.bootstrap()` is a thin caller over it.
public enum SettingsResetNotice {
    /// `nil` when the report warrants nothing: empty, or every fallen-back field is cosmetic (e.g.
    /// `rowDensity`). Otherwise the one notice to post and the one log line to write. The log
    /// message names the fallen-back fields (metadata only -- `SettingsFallbackReport.fields` is
    /// structurally value-free); a whole-blob reset gets a fixed message instead of the literal
    /// sentinel token.
    public static func mapping(for report: SettingsFallbackReport) -> (notice: UserNotice, logMessage: String)? {
        guard report.hasSecurityRelevantFallback else { return nil }
        let logMessage = report.fields.contains(SettingsFallbackReport.wholeBlob)
            ? "Settings reset to defaults: entire settings blob was unreadable"
            : "Settings reset to defaults: " + report.fields.sorted().joined(separator: ", ")
        return (.settingsReset(), logMessage)
    }
}
