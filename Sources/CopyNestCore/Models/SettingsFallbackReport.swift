// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Metadata-only record of which `AppSettings` fields fell back to their default during decode
/// (fix-17). Carries FIELD IDENTIFIERS ONLY, never a decoded or default VALUE -- mirrors fix-26's
/// Bool-only `LaunchFragmentSweepOutcome`, so a fallback event structurally cannot carry a settings
/// value into a log line or a notice.
public struct SettingsFallbackReport: Equatable, Sendable {
    public var fields: Set<String>

    public init(fields: Set<String> = []) {
        self.fields = fields
    }

    public var isEmpty: Bool { fields.isEmpty }

    /// Tier (a) sentinel: the ENTIRE blob was unparseable (not JSON, or the top-level shape isn't
    /// an object), as opposed to tier (b), a single named field inside an otherwise-valid blob.
    /// Not a legal Swift property name, so it can never collide with a real field identifier.
    public static let wholeBlob = "*"

    /// Whether any fallen-back field is security-relevant (auth gates, capture toggles, deny list,
    /// TTLs, secret masking, notice suppression, sync) per CLAUDE.md §6 -- the gate the app maps to
    /// ONE advisory "settings reset" notice plus one metadata-only log line. `wholeBlob` always
    /// counts: a whole-blob reset touches every security field at once. Matched by prefix, not
    /// exact name, so a sub-field report (`"categoryTTLs"` for one corrupt map entry,
    /// `"suppressedNotices.sanitized"` for a dropped kind) still counts toward its parent field.
    public var hasSecurityRelevantFallback: Bool {
        fields.contains { field in
            field == Self.wholeBlob || Self.securityRelevantPrefixes.contains { field.hasPrefix($0) }
        }
    }

    private static let securityRelevantPrefixes: Set<String> = [
        "requireTouchIDOnOpen", "requireTouchIDForCredentials", "maskWhileRecording",
        "idleLockSeconds", "categoryTTLs", "deniedBundleIDs", "captureClipboardImages",
        "screenshotAutoCaptureEnabled", "suppressedNotices", "secretMaskStyle",
        "syncEnabled", "syncedCategories", "autoPasteEnabled", "watchedFolders",
    ]
}

/// Reference-type accumulator threaded through `AppSettings.init(from:)` via `decoder.userInfo`, so
/// per-field fallbacks can be recorded during a single synchronous decode without changing every
/// decode call's return type. `SettingsStore.loadReporting()` installs the box before decoding and
/// reads it back after; a plain `JSONDecoder().decode` call (no box installed, e.g. every existing
/// call site outside `SettingsStore`) leaves `decoder.userInfo` empty, so `box` is nil throughout
/// `init(from:)` and recording is a no-op -- decode behavior is unchanged, only unobserved.
///
/// `@unchecked Sendable`: `Decoder.userInfo` is typed `[CodingUserInfoKey: Any]`, which triggers a
/// Sendable check on the stored value under strict concurrency even though `JSONDecoder().decode`
/// is a single synchronous call -- the box is created, written, and read back within one call
/// stack in `loadReporting()`, never shared across a concurrency boundary.
final class SettingsFallbackBox: @unchecked Sendable {
    private(set) var fields: Set<String> = []

    func record(_ field: String) {
        fields.insert(field)
    }
}

/// The `decoder.userInfo` key `SettingsStore.loadReporting()` installs a `SettingsFallbackBox`
/// under.
enum SettingsCodingUserInfo {
    static let fallbackReportKey = CodingUserInfoKey(rawValue: "ai.copynest.settingsFallbackReport")!
}
