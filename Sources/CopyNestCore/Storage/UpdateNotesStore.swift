// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// Persists ONLY `lastSeenVersion` -- the version whose notes the user has seen. This is
/// app-version bookkeeping the app writes for itself, NOT a user preference, so it lives in
/// its own key rather than in AppSettings (which the settings round-trip tests assert on and
/// which feature-12 will sync to iCloud). No clipboard content, nothing secret. The `.v1`
/// suffix lets a future schema change orphan the old value cleanly.
public struct UpdateNotesStore {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "ai.copynest.lastSeenVersion.v1") {
        self.defaults = defaults
        self.key = key
    }

    /// nil = never recorded (fresh install). The decision treats nil as "don't pop, store now".
    public var lastSeenVersion: String? {
        get { defaults.string(forKey: key) }
        nonmutating set {
            if let newValue { defaults.set(newValue, forKey: key) }
            else { defaults.removeObject(forKey: key) }
        }
    }
}
