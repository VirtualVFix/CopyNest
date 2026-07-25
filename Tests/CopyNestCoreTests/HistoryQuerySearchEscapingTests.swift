// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// fix-22 item 1 (LIKE wildcards unescaped). `HistoryQuery.recent(search:)` builds `%needle%`
/// and binds it into `source_app_name LIKE ? OR source_bundle_id LIKE ?` with NO `ESCAPE`
/// clause, so a `%` or `_` in the needle acts as a SQL wildcard against the metadata columns
/// instead of matching literally. That is a metadata-search correctness/leakage edge: a search
/// for "100%" silently widens to "any string containing 100". These pin literal matching --
/// the fix adds `ESCAPE '\'` and escapes `\`, `%`, `_` in the needle (backslash first).
///
/// The `%`/`_` cases are RED against the current code (they return false-positive rows); the
/// backslash case is a GREEN guard that the fix must not break literal-backslash search.
final class HistoryQuerySearchEscapingTests: ClipStoreTestCase {

    private func searchBundles(_ needle: String) async throws -> Set<String> {
        let rows = try await query.recent(search: needle)
        return Set(rows.compactMap(\.sourceBundleID))
    }

    private func searchAppNames(_ needle: String) async throws -> Set<String> {
        let rows = try await query.recent(search: needle)
        return Set(rows.compactMap(\.sourceAppName))
    }

    // A needle containing `%` must match the literal percent, not act as a wildcard: "100%" must
    // find "100%off" but NOT "100xoff". Current code binds "%100%%" with no ESCAPE, so both match.
    func testMetadataSearchPercentIsLiteralNotWildcard() async throws {
        try await insertTextItem("a", sourceBundleID: "100%off")
        try await insertTextItem("b", sourceBundleID: "100xoff")

        let hits = try await searchBundles("100%")

        XCTAssertTrue(hits.contains("100%off"), "the literal-percent row must still be found")
        XCTAssertFalse(hits.contains("100xoff"),
                       "`%` in the needle must match a literal percent, not act as a wildcard")
        XCTAssertEqual(hits, ["100%off"], "only the literal match, no wildcard false positive")
    }

    // A needle containing `_` must match the literal underscore, not any single char: "a_b" must
    // find "a_b" but NOT "axb". Current code binds "%a_b%" with no ESCAPE, so `_` matches "x".
    func testMetadataSearchUnderscoreIsLiteralNotWildcard() async throws {
        try await insertTextItem("a", sourceBundleID: "a_b")
        try await insertTextItem("b", sourceBundleID: "axb")

        let hits = try await searchBundles("a_b")

        XCTAssertTrue(hits.contains("a_b"), "the literal-underscore row must still be found")
        XCTAssertFalse(hits.contains("axb"),
                       "`_` in the needle must match a literal underscore, not any single char")
        XCTAssertEqual(hits, ["a_b"], "only the literal match, no single-char wildcard false positive")
    }

    // A stored literal backslash must stay findable once the fix adds `ESCAPE '\'`: escaping the
    // needle must double the backslash (`\` -> `\\`) so it still matches the stored value. This is
    // the regression guard for the naive fix that adds ESCAPE but forgets to escape the escape char
    // (which would turn "a\b" into a match for literal "ab" and lose the row).
    func testMetadataSearchLiteralBackslashStillFindable() async throws {
        try await insertTextItem("a", sourceBundleID: "a\\b")
        try await insertTextItem("b", sourceBundleID: "axb")

        let hits = try await searchBundles("a\\b")

        XCTAssertTrue(hits.contains("a\\b"), "a stored literal backslash must stay findable")
        XCTAssertFalse(hits.contains("axb"), "the backslash needle must not match an unrelated row")
        XCTAssertEqual(hits, ["a\\b"], "only the literal-backslash row matches")
    }

    // MARK: - coverage: escapeLikeNeedle ordering (backslash first)

    // The escape order is load-bearing: backslash MUST be doubled BEFORE `%`/`_` are prefixed with
    // it, or the escaping backslashes those two introduce would themselves get doubled. Pin the pure
    // transform's exact output so a refactor can't silently reorder the three replacements.
    func testEscapeLikeNeedleDoublesBackslashBeforeEscapingWildcards() {
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle(""), "", "empty needle escapes to empty")
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("abc"), "abc", "a needle with no metachars is unchanged")
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("\\"), "\\\\", "a lone backslash is doubled")
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("%"), "\\%", "a percent is prefixed with the escape char")
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("_"), "\\_", "an underscore is prefixed with the escape char")
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("100%"), "100\\%")
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("a_b"), "a\\_b")
        // ESCAPE char adjacent to a wildcard: the backslash is doubled first ("\" -> "\\"), THEN the
        // "%" is escaped ("\%"), giving "\\\%" -- three backslashes then percent. The wrong order
        // (escape % first, then double all backslashes) would yield "\\\\%" and lose the literal.
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("\\%"), "\\\\\\%", "backslash-first keeps `\\%` a literal backslash + literal percent")
        XCTAssertEqual(HistoryQuery.escapeLikeNeedle("\\_"), "\\\\\\_")
    }

    // MARK: - coverage: needles that are ONLY wildcards must not become a dragnet

    // A needle that is a bare `%` must match rows CONTAINING a literal percent, never every row.
    // Without ESCAPE the bound pattern "%%%" matches every string -- a metadata-column dragnet.
    func testBarePercentNeedleMatchesOnlyLiteralPercentRows() async throws {
        try await insertTextItem("a", sourceBundleID: "50%")
        try await insertTextItem("b", sourceBundleID: "abc")

        let hits = try await searchBundles("%")

        XCTAssertEqual(hits, ["50%"], "a bare `%` matches only rows with a literal percent, not every row")
    }

    // A needle that is a bare `_` must match rows CONTAINING a literal underscore, never every
    // non-empty row. Without ESCAPE the bound pattern "%_%" matches any string with >= 1 char.
    func testBareUnderscoreNeedleMatchesOnlyLiteralUnderscoreRows() async throws {
        try await insertTextItem("a", sourceBundleID: "a_b")
        try await insertTextItem("b", sourceBundleID: "abc")

        let hits = try await searchBundles("_")

        XCTAssertEqual(hits, ["a_b"], "a bare `_` matches only rows with a literal underscore, not every row")
    }

    // MARK: - coverage: backslash and wildcard are independently literal

    // A stored `50\%` (literal backslash + literal percent) is distinct from a stored `50%`. The
    // `50\%` needle must find only the backslash row; the `50%` needle must find only the plain row.
    // Proves the escape handles a mixed backslash+wildcard sequence without conflating the two.
    func testMixedBackslashAndPercentAreMatchedIndependently() async throws {
        try await insertTextItem("a", sourceBundleID: "50\\%off")   // 5,0,\,%,o,f,f
        try await insertTextItem("b", sourceBundleID: "50%off")     // 5,0,%,o,f,f

        let backslashHits = try await searchBundles("50\\%")
        XCTAssertEqual(backslashHits, ["50\\%off"], "`50\\%` matches the literal backslash+percent row only")

        let percentHits = try await searchBundles("50%")
        XCTAssertEqual(percentHits, ["50%off"], "`50%` matches the plain-percent row only, not the backslashed one")
    }

    // MARK: - coverage: the SECOND searched column (source_app_name) is escaped too

    // The red tests drove source_bundle_id; the WHERE clause also LIKEs source_app_name with the
    // same ESCAPE. Pin that the app-name column gets literal `%` matching as well, so neither
    // metadata column can become a wildcard dragnet. Bundle id is nil here, so the match can only
    // come from source_app_name.
    func testAppNameColumnPercentIsLiteralNotWildcard() async throws {
        try await insertTextItem("a", sourceAppName: "100%off")
        try await insertTextItem("b", sourceAppName: "100xoff")

        let hits = try await searchAppNames("100%")

        XCTAssertEqual(hits, ["100%off"], "the app-name column also matches `%` literally, no wildcard false positive")
    }

    // MARK: - coverage: whitespace-only needle skips the search clause entirely

    // recent() trims the needle and, when empty, drops the LIKE clause (the `!needle.isEmpty`
    // branch). A whitespace-only needle must therefore return ALL non-expired rows, not filter to
    // rows containing spaces -- and never reach escapeLikeNeedle.
    func testWhitespaceOnlyNeedleReturnsAllRowsUnfiltered() async throws {
        try await insertTextItem("a", sourceBundleID: "alpha")
        try await insertTextItem("b", sourceBundleID: "beta")

        let hits = try await searchBundles("   ")

        XCTAssertEqual(hits, ["alpha", "beta"], "a whitespace-only needle is trimmed to empty and applies no filter")
    }
}
