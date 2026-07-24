// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Persists `AppSettings` across launches. Until this existed, settings lived only
/// in memory and reset to `.default` every launch.
///
/// Plain JSON in UserDefaults is the right home here: settings are configuration
/// plus security-scoped folder bookmarks (which are *meant* to be persisted), with
/// no clipboard content and no encryption keys. The master key stays in the Keychain
/// and clip payloads stay in the encrypted store; nothing secret is written here.
///
/// `load()` is forgiving on purpose: a missing blob (first launch) and a corrupt or
/// truncated blob both fall back to `.default` rather than throwing, and a blob from
/// an older build decodes field-by-field through `AppSettings.init(from:)`'s
/// `decodeIfPresent ?? fallback` path, so adding a field never breaks an old file.
public struct SettingsStore {
    private let defaults: UserDefaults
    private let key: String

    /// `key` carries a schema version suffix so a future breaking change can bump it
    /// (orphaning the old blob to a clean `.default`) without a migration dance.
    public init(defaults: UserDefaults = .standard, key: String = "ai.copynest.settings.v1") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AppSettings {
        loadReporting().settings
    }

    /// fix-17: `load()`'s reporting twin, and `load()`'s sole implementation -- installing the
    /// (discarded, when unused) `SettingsFallbackBox` doesn't change what gets decoded, only
    /// whether the fallbacks are observed, so there is exactly one decode-with-fallback path to
    /// keep correct. Returns the settings alongside a `SettingsFallbackReport` (field NAMES only,
    /// never a value). A missing blob (first launch) and a fully-formed blob both report empty. An
    /// unparseable blob (tier a) still degrades to `.default`, but is no longer silent: the report
    /// names `SettingsFallbackReport.wholeBlob`.
    public func loadReporting() -> SettingsLoadResult {
        guard let data = defaults.data(forKey: key) else {
            return SettingsLoadResult(settings: .default, report: SettingsFallbackReport())
        }
        let box = SettingsFallbackBox()
        let decoder = JSONDecoder()
        decoder.userInfo[SettingsCodingUserInfo.fallbackReportKey] = box
        guard let decoded = try? decoder.decode(AppSettings.self, from: data) else {
            return SettingsLoadResult(settings: .default, report: SettingsFallbackReport(fields: [SettingsFallbackReport.wholeBlob]))
        }
        return SettingsLoadResult(settings: decoded, report: SettingsFallbackReport(fields: box.fields))
    }

    public func save(_ settings: AppSettings) {
        // Best-effort: a well-formed AppSettings always encodes, and a config write is
        // never worth crashing the app over.
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}

/// The result of `SettingsStore.loadReporting()`: the decoded (or degraded) settings, plus a
/// metadata-only report of which fields, if any, fell back to their default during decode.
public struct SettingsLoadResult: Equatable, Sendable {
    public let settings: AppSettings
    public let report: SettingsFallbackReport

    public init(settings: AppSettings, report: SettingsFallbackReport) {
        self.settings = settings
        self.report = report
    }
}
