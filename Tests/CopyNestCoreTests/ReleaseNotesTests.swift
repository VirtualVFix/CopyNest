// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// `ReleaseNotesLoader` parses the bundled notes. The security-relevant property is that a
/// missing or corrupt file degrades to EMPTY notes (no badge, no popup) rather than throwing:
/// a broken notes file must never crash launch. The real-bundle canary proves the JSON
/// actually ships in the CopyNestCore resource bundle, keyed to the current version.
final class ReleaseNotesTests: XCTestCase {

    /// The shipped version key. The bundled `release-notes.json` keys its first entry here,
    /// and `Info.plist`'s CFBundleShortVersionString matches; if they ever diverge the
    /// real-bundle canary below fails (that is the point of pinning the literal).
    private let bundledVersionKey = "0.1.0"

    private func json(_ object: [String: Any]) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    // MARK: - Injected data

    /// A well-formed blob decodes and `entry(for:)` returns the entry with its features + fixes.
    func testLoadsValidNotesFromData() {
        let data = json([
            "versions": [
                "1.2.0": [
                    "date": "March 2027",
                    "features": ["Feature A", "Feature B"],
                    "fixes": ["Fix A"]
                ]
            ]
        ])
        let loader = ReleaseNotesLoader(data: data)
        let entry = loader.notes.entry(for: "1.2.0")
        XCTAssertNotNil(entry)
        XCTAssertEqual(entry?.features, ["Feature A", "Feature B"])
        XCTAssertEqual(entry?.fixes, ["Fix A"])
        XCTAssertEqual(entry?.date, "March 2027")
    }

    /// `date` is optional and may be absent (it is cosmetic; the version key carries identity).
    func testEntryDateIsOptional() {
        let data = json([
            "versions": ["1.0.0": ["features": ["X"], "fixes": []]]
        ])
        let entry = ReleaseNotesLoader(data: data).notes.entry(for: "1.0.0")
        XCTAssertNotNil(entry)
        XCTAssertNil(entry?.date)
    }

    /// The model preserves each array in author order. Features rendering ABOVE fixes is the
    /// VIEW's job; the model's contract is just that the two lists come back intact and in
    /// order, so the view can lay features-then-fixes without reordering.
    func testFeaturesAndFixesPreserveOrder() {
        let features = ["first feature", "second feature", "third feature"]
        let fixes = ["first fix", "second fix"]
        let data = json(["versions": ["1.0.0": ["features": features, "fixes": fixes]]])

        let entry = ReleaseNotesLoader(data: data).notes.entry(for: "1.0.0")
        XCTAssertEqual(entry?.features, features, "features stay in author order")
        XCTAssertEqual(entry?.fixes, fixes, "fixes stay in author order")
    }

    /// A version not present in the file -> nil. This is what drives `hasNotesForCurrent =
    /// false` in the decision (an advance to a notes-less version never shows an empty window).
    func testMissingVersionReturnsNil() {
        let data = json(["versions": ["1.0.0": ["features": ["X"], "fixes": []]]])
        let loader = ReleaseNotesLoader(data: data)
        XCTAssertNil(loader.notes.entry(for: "9.9.9"))
    }

    /// Garbage bytes -> empty `versions`, NO throw. A corrupt notes file can't crash launch;
    /// it just means "no What's New".
    func testMalformedJSONDegradesToEmpty() {
        let loader = ReleaseNotesLoader(data: Data("this is not json {{{".utf8))
        XCTAssertTrue(loader.notes.versions.isEmpty, "malformed JSON degrades to empty notes")
        XCTAssertNil(loader.notes.entry(for: bundledVersionKey))
    }

    /// Zero bytes (the path a missing resource takes through `init(bundle:)`) -> empty notes,
    /// no throw.
    func testEmptyDataDegradesToEmpty() {
        let loader = ReleaseNotesLoader(data: Data())
        XCTAssertTrue(loader.notes.versions.isEmpty)
    }

    /// Well-formed JSON whose shape is wrong (an entry missing the required `features`/`fixes`
    /// keys) also degrades to empty rather than throwing: the decode fails as a whole and the
    /// loader falls back to empty notes.
    func testStructurallyWrongJSONDegradesToEmpty() {
        let data = json(["versions": ["1.0.0": ["unexpected": "shape"]]])
        let loader = ReleaseNotesLoader(data: data)
        XCTAssertTrue(loader.notes.versions.isEmpty, "a missing required key degrades to empty")
    }

    // MARK: - Real bundle (the canary that the resource actually ships)

    /// Loads the REAL `release-notes.json` from the CopyNestCore resource bundle via the
    /// parameterless `ReleaseNotesLoader()` (which resolves `Bundle.module` inside the Core
    /// module). This is the canary that the `.process` resource is wired AND the version key
    /// matches: if this FAILS, the JSON is not bundling or the key is wrong (a real bug), not a
    /// test to delete.
    func testRealBundledNotesLoadAndContainCurrentVersionKey() {
        let loader = ReleaseNotesLoader()
        XCTAssertFalse(
            loader.notes.versions.isEmpty,
            "the bundled release-notes.json failed to load — check Package.swift `.process(\"Resources/release-notes.json\")`"
        )
        let entry = loader.notes.entry(for: bundledVersionKey)
        XCTAssertNotNil(
            entry,
            "no entry for \(bundledVersionKey); the JSON key must match Info.plist CFBundleShortVersionString"
        )
        XCTAssertFalse(entry?.features.isEmpty ?? true, "the shipped \(bundledVersionKey) entry lists at least one feature")
    }

    /// The shipped entry renders features ABOVE fixes: both lists are present and non-empty in
    /// the bundled v0.1.0 entry, so the view's features-then-fixes layout has content in the
    /// right order. (The model preserves order; this pins the shipped data has both sections.)
    func testRealBundledEntryHasFeaturesAndFixes() {
        guard let entry = ReleaseNotesLoader().notes.entry(for: bundledVersionKey) else {
            return XCTFail("missing bundled entry for \(bundledVersionKey)")
        }
        XCTAssertFalse(entry.features.isEmpty, "the shipped entry has New features (rendered first)")
        XCTAssertFalse(entry.fixes.isEmpty, "the shipped entry has Fixes (rendered after features)")
    }
}
