// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-06: the persisted transforms config and its source-app rules, mirroring
/// SettingsStoreTests. The security-relevant facts these cases lock:
///   - an imported user script defaults `enabled == false`, so no user JS is available (or
///     auto-applied) until the user turns it on (the §4 "imported scripts start disabled"),
///   - a corrupt blob degrades to `.empty` (no transforms) without throwing, so a damaged
///     document can never enable a script or crash the load,
///   - a rule resolves to its transform by bundle id, but a rule pointing at a
///     disabled/missing script resolves to nil: a script the user turned off cannot fire.
final class TransformStoreTests: XCTestCase {
    /// Throwaway UserDefaults domain per test (the SettingsStoreTests pattern): nothing
    /// touches the real app defaults or leaks across tests. The store's key is fixed
    /// (`ai.copynest.transforms.v1`), so the corrupt-data case writes under that exact key.
    private let storeKey = "ai.copynest.transforms.v1"

    private func makeStore() -> (TransformStore, UserDefaults) {
        let suiteName = "test.copynest.transforms.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        return (TransformStore(defaults: defaults), defaults)
    }

    // 1. save then load returns the equal scripts + rules (the round-trip contract).
    func testRoundTripsScriptsAndRules() {
        let (store, _) = makeStore()
        let script = UserScript(name: "Shout", source: "function transform(i){ return i.toUpperCase() }", enabled: true)
        let config = TransformConfig(
            userScripts: [script],
            rulesByBundleID: ["com.example.app": BuiltinTransform.trimWhitespace.id]
        )

        store.save(config)

        XCTAssertEqual(store.load(), config, "scripts and rules round-trip through UserDefaults JSON")
    }

    // 2. Garbage bytes under the key degrade to .empty (no throw, no crash). Back-compat: a
    // missing key also returns .empty (a fresh install has no transforms).
    func testDegradesToEmptyOnCorruptData() {
        let (store, defaults) = makeStore()

        XCTAssertEqual(store.load(), .empty, "a missing key loads the empty config (back-compat)")

        defaults.set(Data("not json".utf8), forKey: storeKey)
        XCTAssertEqual(store.load(), .empty, "a corrupt blob degrades to empty, never throwing")
    }

    // 3. An imported user script defaults enabled == false, and availableTransforms() excludes
    // it (a disabled script is offered nowhere): JS never runs until the user enables it.
    func testImportedScriptDisabledByDefault() {
        let imported = UserScript(name: "Imported", source: "function transform(i){ return i }")
        XCTAssertFalse(imported.enabled, "a freshly imported script starts disabled (§4)")

        let config = TransformConfig(userScripts: [imported])
        let available = config.availableTransforms()
        XCTAssertEqual(available.count, BuiltinTransform.allCases.count,
                       "only the built-ins are available; the disabled script is excluded")
        XCTAssertFalse(available.contains { $0.id == imported.transformID },
                       "a disabled user script is never offered")

        // Enabling it adds it to the available set (the menu/rule eligibility flips with enabled).
        var enabled = imported
        enabled.enabled = true
        let withEnabled = TransformConfig(userScripts: [enabled]).availableTransforms()
        XCTAssertTrue(withEnabled.contains { $0.id == enabled.transformID }, "an enabled script becomes available")
    }

    // 4. A rule resolves to the mapped transform for a matching bundle id; an unmapped bundle
    // (and a nil bundle) resolves to nil.
    func testRuleResolvesByBundleID() {
        let config = TransformConfig(rulesByBundleID: ["com.example.console": BuiltinTransform.trimWhitespace.id])

        XCTAssertEqual(config.autoTransform(forBundleID: "com.example.console")?.id,
                       BuiltinTransform.trimWhitespace.id,
                       "a matching bundle id resolves to its mapped built-in")
        XCTAssertNil(config.autoTransform(forBundleID: "com.other.app"), "an unmapped bundle id resolves to nil")
        XCTAssertNil(config.autoTransform(forBundleID: nil), "a nil bundle id resolves to nil")
    }

    // 5. A rule pointing at a DISABLED (or deleted) script resolves to nil: re-checking
    // availability means a script the user turned off cannot auto-fire, and a dangling id
    // never crashes. Flipping the script on makes the same rule resolve.
    func testRuleToDisabledScriptResolvesNil() {
        let script = UserScript(name: "Off", source: "function transform(i){ return i }", enabled: false)
        let config = TransformConfig(
            userScripts: [script],
            rulesByBundleID: ["com.example.app": script.transformID]
        )

        XCTAssertNil(config.autoTransform(forBundleID: "com.example.app"),
                     "a rule pointing at a disabled script does not fire")

        // A rule pointing at a script that does not exist at all also resolves to nil.
        let dangling = TransformConfig(rulesByBundleID: ["com.example.app": TransformID(UUID().uuidString)])
        XCTAssertNil(dangling.autoTransform(forBundleID: "com.example.app"),
                     "a rule pointing at a missing script resolves to nil, not a crash")

        // Enable the script: now the same rule resolves to it.
        var enabled = script
        enabled.enabled = true
        let live = TransformConfig(userScripts: [enabled], rulesByBundleID: ["com.example.app": enabled.transformID])
        XCTAssertEqual(live.autoTransform(forBundleID: "com.example.app")?.id, enabled.transformID,
                       "enabling the script lets its rule fire")
    }

    // 6. resolve(explicit:bundleID:) precedence (the rule the paste path runs): an explicit pick
    // wins over a source-app rule; with no explicit pick, the rule applies; an explicit id that
    // is no longer available falls through to the rule; nothing on either side resolves to nil.
    func testResolveExplicitWinsOverRuleThenFallsThrough() {
        let config = TransformConfig(
            rulesByBundleID: ["com.example.console": BuiltinTransform.trimWhitespace.id]
        )

        XCTAssertEqual(config.resolve(explicit: BuiltinTransform.jsonMinify.id, bundleID: "com.example.console")?.id,
                       BuiltinTransform.jsonMinify.id, "an explicit pick wins over the source-app rule")
        XCTAssertEqual(config.resolve(explicit: nil, bundleID: "com.example.console")?.id,
                       BuiltinTransform.trimWhitespace.id, "no explicit pick falls back to the rule")

        // An explicit id that is not available (a dangling script) falls through to the rule.
        let stale = TransformID(UUID().uuidString)
        XCTAssertEqual(config.resolve(explicit: stale, bundleID: "com.example.console")?.id,
                       BuiltinTransform.trimWhitespace.id, "an unavailable explicit id falls through to the rule")
        XCTAssertNil(config.resolve(explicit: stale, bundleID: "com.other.app"),
                     "no explicit pick and no matching rule resolves to nil")
    }
}
