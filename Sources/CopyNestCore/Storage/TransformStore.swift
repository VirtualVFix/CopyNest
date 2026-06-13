// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The persisted transforms document (the ux #12 manager's state): the user's scripts and the
/// per-source-app auto-apply rules. Separate from AppSettings because it is a list-shaped,
/// manager-edited document, not a flat toggle; a corrupt blob degrades to empty without touching
/// the rest of settings.
public struct TransformConfig: Codable, Hashable, Sendable {
    /// User-authored JS scripts. Each starts `enabled == false` on import (§4); only enabled
    /// scripts appear in the menu / are eligible for a rule.
    public var userScripts: [UserScript]
    /// Auto-apply rules keyed by the captured `sourceBundleID` (the SAME field never-capture and
    /// OCR match on). On paste, a matching, non-concealed row auto-applies the mapped transform.
    public var rulesByBundleID: [String: TransformID]

    public init(userScripts: [UserScript] = [], rulesByBundleID: [String: TransformID] = [:]) {
        self.userScripts = userScripts
        self.rulesByBundleID = rulesByBundleID
    }

    public static let empty = TransformConfig()

    /// The transforms the menu offers: every built-in, then every ENABLED user script. A disabled
    /// or absent user script is never offered and never auto-applied.
    public func availableTransforms() -> [Transform] {
        BuiltinTransform.allCases.map(Transform.builtin) +
        userScripts.filter(\.enabled).map(Transform.userScript)
    }

    /// Resolve an id against the currently-available set. Returns nil for an id that is not a
    /// built-in and not an ENABLED user script (a disabled/deleted script never resolves), so a
    /// dangling rule or a stale menu pick degrades to "no transform" instead of firing.
    public func transform(withID id: TransformID) -> Transform? {
        availableTransforms().first { $0.id == id }
    }

    /// The transform a row's source app auto-applies, if any AND if it resolves to an available
    /// (built-in or enabled-script) transform. A rule pointing at a disabled/deleted script
    /// resolves to nil (no surprise: a script the user turned off cannot fire).
    public func autoTransform(forBundleID bundleID: String?) -> Transform? {
        guard let bundleID, let id = rulesByBundleID[bundleID] else { return nil }
        return transform(withID: id)
    }

    /// The one transform-selection rule the paste path needs: an explicit pick (the menu / ⌥⌘↩)
    /// wins when it resolves; otherwise (no pick, or a pick that is no longer available) the source
    /// app's auto-apply rule; otherwise none. Kept here (not in the app) so the precedence is
    /// unit-testable and the concealed guard stays the app's sole concern.
    public func resolve(explicit id: TransformID?, bundleID: String?) -> Transform? {
        id.flatMap(transform(withID:)) ?? autoTransform(forBundleID: bundleID)
    }
}

/// JSON-encodes `TransformConfig` to UserDefaults, degrading to `.empty` on missing or corrupt
/// data. Key suffixed `.v1` for a future schema bump, exactly like SettingsStore.
public struct TransformStore {
    private let defaults: UserDefaults
    private let key = "ai.copynest.transforms.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> TransformConfig {
        guard let data = defaults.data(forKey: key),
              let config = try? JSONDecoder().decode(TransformConfig.self, from: data)
        else { return .empty }
        return config
    }

    public func save(_ config: TransformConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: key)
    }
}
