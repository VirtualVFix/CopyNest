// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The `SearchIndex` actor + its two pure statics. The index is one trigram FTS5
/// table living in an in-memory GRDB queue (no file, no disk). These tests lock the
/// matching contract directly: substring across word boundaries, case folding,
/// multi-term AND, the <3-char qualification rule, and the build/add/remove/wipe
/// lifecycle including the nil-vs-empty distinction the VM falls back on. Running
/// this suite is also the proof that the host SQLite ships the trigram tokenizer.
final class SearchIndexTests: XCTestCase {
    /// Build an index from a literal entry list and read its id set back, the way the
    /// app's rebuild path does (no file ever touched).
    private func makeBuiltIndex(_ entries: [SearchIndexEntry]) async -> SearchIndex {
        let index = SearchIndex()
        await index.rebuildIfNeeded { entries }
        return index
    }

    private func entry(_ text: String, id: UUID = UUID()) -> SearchIndexEntry {
        SearchIndexEntry(id: id, text: text)
    }

    // MARK: - 1-4: the pure matchPattern builder

    // 1. Multi-word needle -> each term quoted, joined with AND (every term must appear).
    func testMatchPatternQuotesAndJoinsTerms() {
        XCTAssertEqual(SearchIndex.matchPattern(for: "rate limiter"), "\"rate\" AND \"limiter\"")
    }

    // 2. The all-terms->=3 rule: ANY short term disqualifies the whole needle, so one
    // dead trigram term can never silently AND the query to zero hits.
    func testMatchPatternRejectsAnyShortTerm() {
        XCTAssertNil(SearchIndex.matchPattern(for: "rate li"), "a short term disqualifies the whole needle")
        XCTAssertNil(SearchIndex.matchPattern(for: "ab"), "a single <3-char term -> nil")
    }

    // 3. A quote inside the needle is doubled inside the quoted string, so user input
    // can never inject FTS5 MATCH syntax.
    func testMatchPatternEscapesEmbeddedQuotes() {
        XCTAssertEqual(SearchIndex.matchPattern(for: "a\"bc"), "\"a\"\"bc\"")
    }

    // 4. Empty / whitespace-only needles don't qualify for the index at all.
    func testMatchPatternEmptyNeedleIsNil() {
        XCTAssertNil(SearchIndex.matchPattern(for: ""))
        XCTAssertNil(SearchIndex.matchPattern(for: "   \t \n "))
    }

    // MARK: - 5-6: real trigram matching over the in-memory table

    // 5. True infix substring matching, case-insensitive: an interior fragment and a
    // whole interior word both find the row, ignoring case.
    func testSubstringMatchIsCaseInsensitive() async {
        let id = UUID()
        let index = await makeBuiltIndex([entry("The Rate-Limiter Retry Storm", id: id)])

        let byFragment = await index.matchingIDs(for: "ate-lim")
        XCTAssertEqual(byFragment, [id], "an interior substring matches, case folded")

        let byWord = await index.matchingIDs(for: "retry")
        XCTAssertEqual(byWord, [id], "a whole interior word matches regardless of case")
    }

    // 6. Multi-term needles require EVERY term (order-independent); a term not present
    // yields an empty set, not nil (the index answered, there is just no match).
    func testMultiTermRequiresAllTerms() async {
        let id = UUID()
        let index = await makeBuiltIndex([entry("alpha bravo", id: id)])

        let bothInOrder = await index.matchingIDs(for: "alpha bravo")
        XCTAssertEqual(bothInOrder, [id])
        let bothReversed = await index.matchingIDs(for: "bravo alpha")
        XCTAssertEqual(bothReversed, [id], "AND is order-independent")

        let oneMissing = await index.matchingIDs(for: "alpha zulu")
        XCTAssertEqual(oneMissing, [], "all-terms AND: a missing term -> empty set, not nil")
    }

    // Matching is diacritic-SENSITIVE (the trigram tokenizer does not fold accents at the
    // macOS 15 floor, and highlightedPreview deliberately matches that, so the highlight
    // never claims a match the index would not make). Locking it here guards against a
    // tokenizer config change silently turning on diacritic folding.
    func testMatchIsDiacriticSensitive() async {
        let id = UUID()
        let index = await makeBuiltIndex([entry("rendez-vous au café", id: id)])

        let exact = await index.matchingIDs(for: "café")
        XCTAssertEqual(exact, [id], "the exact accented form matches")
        let folded = await index.matchingIDs(for: "cafe")
        XCTAssertEqual(folded, [], "the unaccented form does NOT match: diacritics are not folded")
    }

    // MARK: - 7-8: the nil-vs-empty distinction the VM fallback rides on

    // 7. A never-built index cannot answer: nil is the VM's signal to fall back to the
    // preview-substring predicate, distinct from "built, no match".
    func testUnbuiltIndexReturnsNil() async {
        let index = SearchIndex()
        let answer = await index.matchingIDs(for: "anything")
        XCTAssertNil(answer, "an unbuilt index returns nil (fallback signal), never an empty set")
    }

    // 8. A built index that genuinely matches nothing returns an empty set (ready, no
    // hit), the load-bearing other half of nil-vs-empty.
    func testBuiltIndexReturnsEmptySetForNoMatch() async {
        let index = await makeBuiltIndex([entry("hello world")])
        let answer = await index.matchingIDs(for: "zzz")
        XCTAssertEqual(answer, [], "a built index with no hit answers empty, not nil")
    }

    // MARK: - 9-11: add / remove / wipe lifecycle

    // 9. add() is an upsert keyed on id: re-adding the same id replaces its text, so the
    // old text stops matching, the new text matches, and there is exactly one hit.
    func testAddIsIdempotentPerID() async {
        let id = UUID()
        let index = await makeBuiltIndex([entry("original content", id: id)])

        await index.add(id: id, text: "replacement content")

        let oldGone = await index.matchingIDs(for: "original")
        XCTAssertEqual(oldGone, [], "the replaced text no longer matches")
        let newHit = await index.matchingIDs(for: "replacement")
        XCTAssertEqual(newHit, [id], "the new text matches, exactly one entry for the id")
    }

    // 10. remove() drops only the named ids; untouched entries keep matching.
    func testRemoveDropsEntries() async {
        let keep = UUID()
        let drop = UUID()
        let index = await makeBuiltIndex([
            entry("keepme alpha", id: keep),
            entry("dropme alpha", id: drop),
        ])

        await index.remove(ids: [drop])

        let removed = await index.matchingIDs(for: "dropme")
        XCTAssertEqual(removed, [], "the removed id stops matching")
        let survivor = await index.matchingIDs(for: "keepme")
        XCTAssertEqual(survivor, [keep], "an untouched entry is unaffected")
        let shared = await index.matchingIDs(for: "alpha")
        XCTAssertEqual(shared, [keep], "only the survivor remains for the shared term")
    }

    // 11. wipe() (the lock path) makes the index unavailable -> matchingIDs returns nil;
    // a subsequent rebuildIfNeeded with fresh entries restores answering. The full
    // lock -> reopen cycle.
    func testWipeMakesUnavailableAndRebuildRestores() async {
        let first = UUID()
        let index = await makeBuiltIndex([entry("before lock", id: first)])
        let beforeWipe = await index.matchingIDs(for: "before")
        XCTAssertEqual(beforeWipe, [first], "precondition: the built index answers")

        await index.wipe()
        let afterWipe = await index.matchingIDs(for: "before")
        XCTAssertNil(afterWipe, "after wipe the index is unavailable (nil), the lock hygiene")

        let second = UUID()
        let reopened = [SearchIndexEntry(id: second, text: "after reopen")]
        await index.rebuildIfNeeded { reopened }
        let afterRebuild = await index.matchingIDs(for: "reopen")
        XCTAssertEqual(afterRebuild, [second], "rebuildIfNeeded restores a wiped index")
        let oldGone = await index.matchingIDs(for: "before")
        XCTAssertEqual(oldGone, [], "the pre-lock content did not survive the wipe")
    }
}
