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
        guard
            let data = defaults.data(forKey: key),
            let decoded = try? JSONDecoder().decode(AppSettings.self, from: data)
        else { return .default }
        return decoded
    }

    public func save(_ settings: AppSettings) {
        // Best-effort: a well-formed AppSettings always encodes, and a config write is
        // never worth crashing the app over.
        guard let data = try? JSONEncoder().encode(settings) else { return }
        defaults.set(data, forKey: key)
    }
}
