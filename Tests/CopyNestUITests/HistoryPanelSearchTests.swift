// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
import GRDB
import CryptoKit
@testable import CopyNestCore
@testable import CopyNestUI

/// feature-03: the VM search flow over a store-backed `HistoryPanelViewModel` with an
/// injected `FakeSearchIndex`. The load-bearing invariants under test: the FTS id set
/// NARROWS `allRows` (an id absent from the gated query can never surface), the
/// source-app metadata half unions so masked rows stay findable, a nil index answer
/// falls back to today's preview-substring predicate, pill counts read the matched
/// set, and highlighting marks each term only on rendered (mask-gated) text.
/// Determinism: drive `refilter` directly and `await vm.searchTask?.value`, no sleeps.
@MainActor
final class HistoryPanelSearchTests: XCTestCase {
    /// A controllable `SearchIndexing` for the VM read path: a settable `result`
    /// (nil = "fall back", a set = the FTS hit ids), recording every needle queried.
    /// `@MainActor` so the test reads/writes its state without a concurrency hop, and
    /// `@unchecked Sendable` to satisfy the `Sendable` protocol; all access is on the
    /// MainActor, where the VM's searchTask awaits it.
    @MainActor
    final class FakeSearchIndex: SearchIndexing, @unchecked Sendable {
        var result: Set<UUID>?
        private(set) var queries: [String] = []
        private(set) var addedEntries: [(id: UUID, text: String)] = []
        private(set) var removedIDs: [UUID] = []

        init(result: Set<UUID>? = nil) { self.result = result }

        func add(id: UUID, text: String) async { addedEntries.append((id, text)) }
        func remove(ids: [UUID]) async { removedIDs.append(contentsOf: ids) }
        func matchingIDs(for needle: String) async -> Set<UUID>? {
            queries.append(needle)
            return result
        }
    }

    /// A `SearchIndexing` whose `matchingIDs` SUSPENDS until the test releases it, so a search can
    /// be observed genuinely in-flight when the panel hides (fix-11: `panelDidHide` must cancel
    /// `searchTask`). Mirrors `HistoryPanelLockTests.BlockingAuthGate`. `@MainActor`, all access on
    /// the main actor where the VM's searchTask awaits it.
    @MainActor
    final class BlockingSearchIndex: SearchIndexing, @unchecked Sendable {
        var result: Set<UUID>?
        private var continuation: CheckedContinuation<Set<UUID>?, Never>?
        var isWaiting: Bool { continuation != nil }
        init(result: Set<UUID>? = nil) { self.result = result }
        func add(id: UUID, text: String) async {}
        func remove(ids: [UUID]) async {}
        func matchingIDs(for needle: String) async -> Set<UUID>? {
            // fix-11 review MINOR 6: a second call while one is still parked would overwrite
            // `continuation` and leak the first CheckedContinuation (GRDB/Swift Concurrency traps
            // a leaked continuation at process exit, but by then the failure is far from its
            // cause). Test-only fixture, so a hard precondition -- not a production guard -- is
            // the right weight here: it fails the offending test at the call site instead.
            precondition(continuation == nil,
                        "BlockingSearchIndex.matchingIDs called again while a prior call is still parked")
            return await withCheckedContinuation { continuation = $0 }
        }
        func release() {
            let c = continuation
            continuation = nil
            c?.resume(returning: result)
        }
    }

    // MARK: - Harness

    private func makeVM(
        index: SearchIndexing?,
        settings: AppSettings = .default
    ) throws -> (vm: HistoryPanelViewModel, store: ClipStore, query: HistoryQuery, crypto: CryptoBox) {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(query: query, settings: settings, searchIndex: index)
        return (vm, store, query, crypto)
    }

    /// Inserts one plain-text item with an optional source-app name (so the metadata
    /// half of the union has something to match). `content_hash` is UNIQUE per call.
    @discardableResult
    private func insertTextItem(
        _ text: String,
        primaryType: PrimaryType = .text,
        redacted: Bool = false,
        labels: Set<ClassifierLabel> = [],
        sourceAppName: String? = nil,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: primaryType,
            sourceAppName: sourceAppName,
            redacted: redacted,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            classifierLabels: labels,
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    // MARK: - 1. The content half: an FTS hit beyond the 140-char preview window surfaces

    func testIndexHitBeyondPreviewWindowSurfacesRow() async throws {
        let index = FakeSearchIndex()
        let (vm, store, _, crypto) = try makeVM(index: index)
        // The needle sits well past char 140, so a preview-substring search would miss it.
        let body = String(repeating: "x", count: 200) + " needlebeyond"
        let id = try await insertTextItem(body, into: store, crypto: crypto)
        await vm.reload()
        XCTAssertFalse(vm.rows.first?.preview.contains("needlebeyond") ?? true,
                       "precondition: the match is past the 140-char preview window")

        index.result = [id]   // the FTS index found it by full content
        vm.refilter(searchText: "needlebeyond", filter: .all)
        await vm.searchTask?.value

        XCTAssertEqual(vm.rows.map(\.id), [id], "the index hit surfaces a row the preview substring would miss")
    }

    // MARK: - 2. The metadata half: a masked row stays findable by source app

    func testSourceAppMatchStillSurfacesMaskedRow() async throws {
        let index = FakeSearchIndex(result: [])   // content half: no hit (the row is masked, never indexed)
        let (vm, store, _, crypto) = try makeVM(index: index)
        let credentialID = try await insertTextItem(
            "ghp_secret", primaryType: .credential, labels: [.githubPAT],
            sourceAppName: "1Password", into: store, crypto: crypto
        )
        await vm.reload()

        vm.refilter(searchText: "1password", filter: .all)
        await vm.searchTask?.value

        XCTAssertEqual(vm.rows.map(\.id), [credentialID],
                       "the metadata half surfaces a masked row by source app; search reveals nothing the list doesn't")
    }

    // MARK: - 3. THE narrowing invariant: the index can NARROW, never ADD

    func testIndexCannotAddRowOutsideGatedQuery() async throws {
        let index = FakeSearchIndex()
        let (vm, store, _, crypto) = try makeVM(index: index)
        try await insertTextItem("a real row", into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(vm.rows.count, 1, "precondition: one gated row is loaded")

        // The index returns a UUID that is NOT in allRows (stale, deleted elsewhere, or
        // maliciously imagined). It must never surface a row the gated query refused.
        index.result = [UUID()]
        vm.refilter(searchText: "anything", filter: .all)
        await vm.searchTask?.value

        XCTAssertTrue(vm.rows.isEmpty, "a foreign index id cannot add a row outside the gated query")
    }

    // MARK: - 4. nil answer -> byte-identical fallback to today's preview+sourceApp predicate

    func testNilIndexAnswerFallsBackToPreviewSubstring() async throws {
        let index = FakeSearchIndex(result: nil)   // unbuilt / wiped / unqualified needle
        let (vm, store, _, crypto) = try makeVM(index: index)
        let matchID = try await insertTextItem("findable preview text", into: store, crypto: crypto)
        try await insertTextItem("unrelated", into: store, crypto: crypto)
        await vm.reload()

        vm.refilter(searchText: "findable", filter: .all)
        await vm.searchTask?.value

        XCTAssertEqual(vm.rows.map(\.id), [matchID],
                       "a nil index answer falls back to the preview-substring predicate")
    }

    // MARK: - 5. Empty needle is synchronous and cancels any pending task

    func testEmptyNeedleIsSynchronousAndCancelsPending() async throws {
        let index = FakeSearchIndex(result: [])
        let (vm, store, _, crypto) = try makeVM(index: index)
        try await insertTextItem("alpha", into: store, crypto: crypto)
        try await insertTextItem("bravo", into: store, crypto: crypto)
        await vm.reload()

        // Start a non-empty (async) search, then immediately clear it.
        vm.refilter(searchText: "alpha", filter: .all)
        let pending = vm.searchTask
        vm.refilter(searchText: "", filter: .all)

        // The empty path applied synchronously (no task created for it) and shows all rows.
        XCTAssertEqual(vm.rows.count, 2, "clearing the search applies instantly, showing all rows")
        await pending?.value
        XCTAssertEqual(vm.rows.count, 2, "the superseded async result was cancelled, not applied")
    }

    // MARK: - 6 & 7. Pill counts read the matched set during search; all rows when empty

    func testCountsReflectMatchedSetDuringSearch() async throws {
        let index = FakeSearchIndex()
        let (vm, store, _, crypto) = try makeVM(index: index)
        let textHit = try await insertTextItem("the matching note", primaryType: .text, into: store, crypto: crypto)
        let linkHit = try await insertTextItem("matching link", primaryType: .link, into: store, crypto: crypto)
        try await insertTextItem("unrelated text", primaryType: .text, into: store, crypto: crypto)
        await vm.reload()

        index.result = [textHit, linkHit]   // two of the three rows match
        vm.refilter(searchText: "matching", filter: .all)
        await vm.searchTask?.value

        XCTAssertEqual(vm.count(for: .all), 2, "All pill counts the matched superset")
        XCTAssertEqual(vm.count(for: .text), 1, "the Text pill counts only matched text rows")
        XCTAssertEqual(vm.count(for: .link), 1, "the Link pill counts only matched link rows")
    }

    func testEmptySearchCountsAllRows() async throws {
        let index = FakeSearchIndex()
        let (vm, store, _, crypto) = try makeVM(index: index)
        try await insertTextItem("one", primaryType: .text, into: store, crypto: crypto)
        try await insertTextItem("two", primaryType: .text, into: store, crypto: crypto)
        try await insertTextItem("a link", primaryType: .link, into: store, crypto: crypto)
        await vm.reload()

        // No search active: searchMatchedRows == allRows, so counts are the old allRows counts.
        XCTAssertEqual(vm.count(for: .all), 3)
        XCTAssertEqual(vm.count(for: .text), 2)
        XCTAssertEqual(vm.count(for: .link), 1)
    }

    // MARK: - 8. Stale result discard: refilter A then B, the live one wins

    func testStaleSearchResultIsDiscarded() async throws {
        let index = FakeSearchIndex()
        let (vm, store, _, crypto) = try makeVM(index: index)
        let alpha = try await insertTextItem("alpha row", into: store, crypto: crypto)
        let bravo = try await insertTextItem("bravo row", into: store, crypto: crypto)
        await vm.reload()

        index.result = [alpha]
        vm.refilter(searchText: "alpha", filter: .all)
        let firstTask = vm.searchTask
        index.result = [bravo]
        vm.refilter(searchText: "bravo", filter: .all)

        await firstTask?.value        // the A search (cancelled, must not publish)
        await vm.searchTask?.value    // the B search (the live one)

        XCTAssertEqual(vm.rows.map(\.id), [bravo], "the live search wins; the superseded A result is discarded")
    }

    // MARK: - 9 & 10. highlightedPreview: marks each term, passes through on empty needle

    func testHighlightedPreviewMarksEachTermCaseInsensitive() {
        let attributed = highlightedPreview("Rate Limiter retries the rate", needle: "rate limiter")

        var emphasizedRuns = 0
        for run in attributed.runs where run.inlinePresentationIntent == .stronglyEmphasized {
            emphasizedRuns += 1
            let fragment = String(attributed[run.range].characters)
            XCTAssertTrue(fragment.lowercased() == "rate" || fragment.lowercased() == "limiter",
                          "only query terms are emphasized, got \(fragment)")
        }
        // Two "rate" (case-insensitive) + one "limiter" = three emphasized occurrences.
        XCTAssertEqual(emphasizedRuns, 3, "every case-insensitive occurrence of each term is marked")

        // A run that is not part of any term carries no emphasis (non-matches stay plain).
        XCTAssertTrue(attributed.runs.contains { $0.inlinePresentationIntent == nil },
                      "the non-matching text between terms is not emphasized")

        // Defense in depth: a masked row's rendered preview is "" (feature-01 never
        // decrypts it; maskedDisplay routes it to .masked, never here), so highlighting
        // over it is inert and can never leak a secret or its length.
        let masked = highlightedPreview("", needle: "rate limiter")
        XCTAssertEqual(String(masked.characters), "")
        XCTAssertFalse(masked.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized },
                       "a masked (empty-preview) row never gets highlighting")
    }

    func testHighlightedPreviewEmptyNeedlePassthrough() {
        let text = "no search active here"
        let attributed = highlightedPreview(text, needle: "")

        XCTAssertEqual(String(attributed.characters), text, "the text is unchanged")
        let anyEmphasis = attributed.runs.contains { $0.inlinePresentationIntent == .stronglyEmphasized }
        XCTAssertFalse(anyEmphasis, "an empty needle returns the plain attributed text, no highlighting")
    }

    // MARK: - fix-11: hide cancels an in-flight search

    // A search parked in the index when the panel hides must not land its (now stale) result:
    // `panelDidHide` -> `wipeTransientContent` cancels `searchTask`, and the cancelled task's
    // `guard !Task.isCancelled` drops the late answer. Mirror of the detail-load cancel
    // (HistoryPanelLockTests test 42) on the search path. The stale index answer here ([]) WOULD
    // have narrowed the two rows to none, so a landed result is observable as an emptied list.
    func testPanelDidHideCancelsInFlightSearchAndStaleResultIsDropped() async throws {
        let index = BlockingSearchIndex(result: [])   // a stale answer that WOULD narrow rows to none
        var settings = AppSettings.default
        settings.idleLockSeconds = 0                  // hide arms no real idle timer in this hermetic test
        let (vm, store, _, crypto) = try makeVM(index: index, settings: settings)
        try await insertTextItem("row one", into: store, crypto: crypto)
        try await insertTextItem("row two", into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(vm.rows.count, 2, "precondition: both rows are listed")

        vm.refilter(searchText: "needle", filter: .all)   // spawns searchTask, parks inside the index
        while !index.isWaiting { await Task.yield() }
        let task = vm.searchTask

        vm.panelDidHide()                 // cancels searchTask via wipeTransientContent
        index.release()                   // the index answers only AFTER the hide
        await task?.value

        XCTAssertEqual(vm.rows.count, 2,
                       "the stale search result never lands: hide keeps the rows, the cancelled search does not narrow them")
        XCTAssertEqual(vm.searchText, "", "hide dropped the needle")
    }
}
#endif
