// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The bundled release notes: a map of version string -> that version's entry. Features
/// render ABOVE fixes everywhere (the product goal). Plain Codable over a small JSON file
/// shipped read-only in the app bundle; no network, no clipboard content, nothing secret.
public struct ReleaseNotes: Codable, Equatable, Sendable {
    public struct Entry: Codable, Equatable, Sendable {
        public let features: [String]
        public let fixes: [String]
        /// Optional human label for the window header ("June 2026"); the version string is
        /// always available from the key, so this is cosmetic and may be absent.
        public let date: String?

        public init(features: [String], fixes: [String], date: String? = nil) {
            self.features = features
            self.fixes = fixes
            self.date = date
        }
    }

    /// Keyed by CFBundleShortVersionString value, e.g. "0.1.0".
    public let versions: [String: Entry]

    public init(versions: [String: Entry]) {
        self.versions = versions
    }

    public func entry(for version: String) -> Entry? { versions[version] }
}

/// Loads `ReleaseNotes` from injected bytes (tests) or the Core bundle (production). The
/// loader degrades a missing/corrupt file to EMPTY notes rather than throwing: a broken
/// notes file must never crash launch or pop an error -- it just means "no What's New".
public struct ReleaseNotesLoader: Sendable {
    public let notes: ReleaseNotes

    /// Test/explicit seam: decode from bytes. Malformed JSON -> empty notes (no throw).
    public init(data: Data) {
        self.notes = (try? JSONDecoder().decode(ReleaseNotes.self, from: data))
            ?? ReleaseNotes(versions: [:])
    }

    /// Production: read `release-notes.json` from the given bundle (defaults to the
    /// CopyNestCore resource bundle). A missing resource (should never happen once bundled)
    /// or unreadable bytes -> empty notes. `Bundle.module` is resolved in the body, not as a
    /// default argument: the SPM-generated `module` accessor is internal and cannot appear in
    /// a public default value, so the parameterless overload below is the real-bundle entry.
    public init(bundle: Bundle, resource: String = "release-notes", ext: String = "json") {
        let data = bundle.url(forResource: resource, withExtension: ext)
            .flatMap { try? Data(contentsOf: $0) }
        self.init(data: data ?? Data())
    }

    /// Production convenience: read the notes shipped in the CopyNestCore resource bundle.
    public init() {
        self.init(bundle: .module)
    }
}
