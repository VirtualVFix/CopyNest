// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// ui-10 adds one `AppSettings` field, `showUpdateNotesOnLaunch`. It must default true and a
/// pre-ui-10 settings blob (which has no such key) must decode to true via the
/// `decodeIfPresent ?? fallback` back-compat pattern — otherwise an upgrade would silently
/// suppress the changelog for existing users. Defaulting a CHANGELOG flag to true on absence
/// is safe (unlike a capture toggle): it only shows release notes, never weakens a secret.
final class AppSettingsUpdateNotesTests: XCTestCase {

    func testDefaultIsTrue() {
        XCTAssertTrue(AppSettings.default.showUpdateNotesOnLaunch)
    }

    /// A blob written by a pre-ui-10 build (no `showUpdateNotesOnLaunch` key) decodes to the
    /// default true, not nil/garbage. This is the field's back-compat contract, asserted
    /// directly through the Codable path.
    func testPreUI10BlobDecodesToTrue() throws {
        let blob = Data(#"{"maxItems": 25}"#.utf8)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: blob)
        XCTAssertTrue(
            decoded.showUpdateNotesOnLaunch,
            "an older settings blob missing the key must decode to the default (true)"
        )
    }

    /// The field round-trips through encode/decode when explicitly set false (the opt-out),
    /// proving it persists rather than always falling back to the default.
    func testOptOutRoundTrips() throws {
        var settings = AppSettings.default
        settings.showUpdateNotesOnLaunch = false
        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: data)
        XCTAssertFalse(decoded.showUpdateNotesOnLaunch, "the opt-out persists across a round-trip")
    }
}
