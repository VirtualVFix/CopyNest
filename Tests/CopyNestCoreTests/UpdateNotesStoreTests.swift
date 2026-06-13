// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// `UpdateNotesStore` persists only `lastSeenVersion` (app-version bookkeeping, not a user
/// preference). nil means "never recorded" — the fresh-install signal the decision reads.
final class UpdateNotesStoreTests: XCTestCase {
    /// Each test gets a throwaway UserDefaults domain, mirroring SettingsStoreTests, so
    /// nothing touches the real app defaults or leaks between tests.
    private func makeStore() -> UpdateNotesStore {
        let suiteName = "test.copynest.updatenotes.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suiteName)!
        let store = UpdateNotesStore(defaults: defaults, key: "lastSeenVersion")
        // Capture only the Sendable suite name and clear the domain by name on the shared
        // instance, avoiding sending the non-Sendable `defaults` into the teardown block.
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
        return store
    }

    /// A clean suite reads nil: the decision treats this as a fresh install.
    func testFreshStoreReturnsNil() {
        XCTAssertNil(makeStore().lastSeenVersion)
    }

    /// Set then read round-trips the version string.
    func testSetThenReadRoundTrips() {
        let store = makeStore()
        store.lastSeenVersion = "0.1.0"
        XCTAssertEqual(store.lastSeenVersion, "0.1.0")
    }

    /// Writing a newer value overwrites the old one (the viewed-transition advance).
    func testOverwriteAdvancesValue() {
        let store = makeStore()
        store.lastSeenVersion = "0.1.0"
        store.lastSeenVersion = "0.2.0"
        XCTAssertEqual(store.lastSeenVersion, "0.2.0")
    }

    /// Setting nil clears the key, so it reads nil again (removeObject, not an empty string).
    func testSetNilClears() {
        let store = makeStore()
        store.lastSeenVersion = "0.1.0"
        store.lastSeenVersion = nil
        XCTAssertNil(store.lastSeenVersion)
    }
}
