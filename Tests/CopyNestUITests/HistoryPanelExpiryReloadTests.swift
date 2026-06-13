// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
import Combine
import GRDB
import CryptoKit
@testable import CopyNestCore
@testable import CopyNestUI

/// fix-03: the one-shot expiry reload contract on `HistoryPanelViewModel`. After every
/// reload the VM schedules exactly one follow-up at the earliest UNPINNED `expires_at`
/// plus a fixed slack; firing it re-runs the query gate (which hides the expired row)
/// and re-derives the next boundary. No expiry logic lives here: the schedule only
/// chooses *when* to re-run `HistoryQuery.recent(now:)`. The clock and the scheduler are
/// injected, so every case is deterministic with no real sleeps, no `Task.yield` spins,
/// and no timeout-backed expectations.
@MainActor
final class HistoryPanelExpiryReloadTests: XCTestCase {
    // Past-epoch base ON PURPOSE: if reload() ever stops threading the injected clock
    // into recent(now:), every row expiring after `base` is already expired against the
    // real wall clock and the first visibility assertion of each test fails loudly.
    private let base = Date(timeIntervalSince1970: 1_750_000_000)

    // MARK: - Harness

    /// A movable clock the VM reads via `now: { clock.now }`. Tests advance it to step
    /// over a TTL boundary instead of sleeping.
    @MainActor
    final class MutableClock {
        var now: Date
        init(_ now: Date) { self.now = now }
    }

    /// Stands in for `systemExpiryScheduler`: records each requested fire date, holds the
    /// one pending action, and fires it on command by awaiting it directly. `cancelCount`
    /// counts AnyCancellable releases (re-schedule or panelDidHide).
    @MainActor
    final class ExpirySchedulerSpy {
        private(set) var scheduledDates: [Date] = []
        private(set) var cancelCount = 0
        private var pending: (@MainActor () async -> Void)?
        var hasPending: Bool { pending != nil }

        func schedule(_ fireAt: Date, _ action: @escaping @MainActor () async -> Void) -> AnyCancellable {
            scheduledDates.append(fireAt)
            pending = action
            return AnyCancellable { [weak self] in
                // Cancellation always happens on the MainActor here (the VM assigns the
                // handle from MainActor methods); assumeIsolated bridges AnyCancellable's
                // non-isolated cancel closure under strict concurrency. Drop `pending` too
                // so a cancelled schedule can't fire, mirroring real cancellation (and so
                // `hasPending` reads false after panelDidHide).
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.cancelCount += 1
                    self.pending = nil
                }
            }
        }

        func fire() async {
            guard let action = pending else { return XCTFail("nothing scheduled") }
            pending = nil
            await action()
        }
    }

    /// Builds a VM over a fresh in-memory store wired to a clock parked at `base` and a
    /// fresh spy, returning both so a test can advance the clock and inspect the schedule.
    /// The `now`/`scheduleReload` pair is the production-mirroring seam: both are injected
    /// so the schedule date and the expiry gate read the same instant.
    private func makeVM(
        searchIndex: SearchIndexing? = nil,
        settings: AppSettings = .default
    ) throws -> (
        vm: HistoryPanelViewModel, store: ClipStore, query: HistoryQuery,
        crypto: CryptoBox, clock: MutableClock, spy: ExpirySchedulerSpy
    ) {
        let clock = MutableClock(base)
        let spy = ExpirySchedulerSpy()
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let store = try ClipStore(databasePath: ":memory:", crypto: crypto)
        let query = HistoryQuery(dbQueue: store.dbQueue, crypto: crypto)
        let vm = HistoryPanelViewModel(
            query: query,
            settings: settings,
            now: { clock.now },
            scheduleReload: { spy.schedule($0, $1) },
            searchIndex: searchIndex
        )
        return (vm, store, query, crypto, clock, spy)
    }

    /// Inserts one plain-text item, mirroring `ClipStoreTestCase.insertTextItem`'s
    /// `expiresAt:`/`pinned:` params (that Core helper is not importable from the UI test
    /// target, so it's duplicated here per the established precedent). `content_hash` is
    /// UNIQUE, so each call gets a distinct random hash or INSERT OR REPLACE would collapse
    /// rows. Returns the id.
    @discardableResult
    private func insertTextItem(
        _ text: String,
        expiresAt: Date? = nil,
        pinned: Bool = false,
        into store: ClipStore,
        crypto: CryptoBox
    ) async throws -> UUID {
        let bytes = Data(text.utf8)
        let item = ClipItem(
            contentRefs: [ContentRef(uti: PasteboardUTI.utf8PlainText, storage: .inline(bytes), byteSize: bytes.count)],
            primaryType: .text,
            expiresAt: expiresAt,
            pinned: pinned,
            byteSize: bytes.count,
            contentHash: Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }),
            encryption: EncryptionMetadata(keyID: crypto.keyID)
        )
        try await store.insert(item)
        return item.id
    }

    /// The fire date the VM should request for a row expiring at `expiresAt`: boundary
    /// plus the internal slack. Compared via `timeIntervalSince1970` with accuracy to
    /// dodge `Date` floating-point identity questions.
    private func expectedFire(for expiresAt: Date) -> Date {
        expiresAt.addingTimeInterval(HistoryPanelViewModel.expiryReloadSlack)
    }

    private func assertFireDate(
        _ actual: Date,
        equals expectedExpiry: Date,
        _ message: String = "",
        file: StaticString = #filePath,
        line: UInt = #line
    ) {
        XCTAssertEqual(
            actual.timeIntervalSince1970,
            expectedFire(for: expectedExpiry).timeIntervalSince1970,
            accuracy: 0.001,
            message,
            file: file,
            line: line
        )
    }

    // MARK: - 1. Earliest unpinned expiry wins; pinned rows never schedule

    func testReloadSchedulesAtEarliestUnpinnedExpiryPlusSlack() async throws {
        let (vm, store, _, crypto, _, spy) = try makeVM()

        try await insertTextItem("far", expiresAt: base.addingTimeInterval(100), into: store, crypto: crypto)
        try await insertTextItem("near", expiresAt: base.addingTimeInterval(50), into: store, crypto: crypto)
        // Pinned row expiring EARLIER than the earliest unpinned: must be ignored.
        try await insertTextItem("pinned", expiresAt: base.addingTimeInterval(30), pinned: true, into: store, crypto: crypto)
        try await insertTextItem("forever", into: store, crypto: crypto)

        await vm.reload()

        XCTAssertEqual(spy.scheduledDates.count, 1, "one schedule per reload")
        assertFireDate(
            spy.scheduledDates[0],
            equals: base.addingTimeInterval(50),
            "the earliest UNPINNED expiry wins; the pinned row's earlier date is excluded"
        )
    }

    // MARK: - 2. A TTL-free panel runs no timer

    func testNoTTLRowsScheduleNothing() async throws {
        let (vm, store, _, crypto, _, spy) = try makeVM()

        try await insertTextItem("a", into: store, crypto: crypto)
        try await insertTextItem("b", into: store, crypto: crypto)

        await vm.reload()

        XCTAssertTrue(spy.scheduledDates.isEmpty, "nil-expiry rows schedule nothing")
        XCTAssertFalse(spy.hasPending, "no pending reload when no row carries a TTL")
    }

    // MARK: - 3. An all-pinned panel never wakes itself

    func testAllPinnedTTLRowsScheduleNothing() async throws {
        let (vm, store, _, crypto, _, spy) = try makeVM()

        try await insertTextItem("p1", expiresAt: base.addingTimeInterval(50), pinned: true, into: store, crypto: crypto)
        try await insertTextItem("p2", expiresAt: base.addingTimeInterval(100), pinned: true, into: store, crypto: crypto)

        await vm.reload()

        XCTAssertTrue(spy.scheduledDates.isEmpty, "pinning is the explicit keep; pinned TTLs never schedule")
        XCTAssertFalse(spy.hasPending)
    }

    // MARK: - 4. Security: an expired row leaves the open panel at its boundary, nothing re-scheduled

    func testFireDropsExpiredRowAndSchedulesNothingFurther() async throws {
        let (vm, store, _, crypto, clock, spy) = try makeVM()

        let expiringID = try await insertTextItem("expiring", expiresAt: base.addingTimeInterval(50), into: store, crypto: crypto)
        let foreverID = try await insertTextItem("forever", into: store, crypto: crypto)

        await vm.reload()
        // This 2-row assertion is also the clock-threading proof: a real wall clock would
        // have already expired the base+50 row, leaving one row here.
        XCTAssertEqual(vm.rows.count, 2, "at base, the TTL row is still visible")
        XCTAssertTrue(vm.rows.contains { $0.id == expiringID })
        XCTAssertEqual(spy.scheduledDates.count, 1)

        // Step past the boundary and let the scheduled reload run.
        clock.now = base.addingTimeInterval(51)
        await spy.fire()

        XCTAssertFalse(vm.rows.contains { $0.id == expiringID }, "the expired row is gone from the visible panel")
        XCTAssertTrue(vm.rows.contains { $0.id == foreverID }, "the surviving no-TTL row stays")
        XCTAssertEqual(vm.rows.count, 1)
        XCTAssertNotNil(vm.selectedID, "selection stays valid after the row drops")
        XCTAssertTrue(vm.rows.contains { $0.id == vm.selectedID }, "selection points at a surviving row")
        XCTAssertEqual(spy.scheduledDates.count, 1, "no TTL left after the drop, so nothing is re-scheduled")
        XCTAssertFalse(spy.hasPending)
    }

    // MARK: - 5. Security: the open panel walks each boundary, one shot at a time

    func testFireReschedulesForNextEarliestExpiry() async throws {
        let (vm, store, _, crypto, clock, spy) = try makeVM()

        let firstID = try await insertTextItem("first", expiresAt: base.addingTimeInterval(50), into: store, crypto: crypto)
        let secondID = try await insertTextItem("second", expiresAt: base.addingTimeInterval(100), into: store, crypto: crypto)

        await vm.reload()
        XCTAssertEqual(vm.rows.count, 2, "at base both TTL rows are visible (clock-threading proof)")
        XCTAssertEqual(spy.scheduledDates.count, 1)
        assertFireDate(spy.scheduledDates[0], equals: base.addingTimeInterval(50), "first schedule at the earlier boundary")

        // Cross the first boundary (but not the second) and fire.
        clock.now = base.addingTimeInterval(51)
        await spy.fire()

        XCTAssertFalse(vm.rows.contains { $0.id == firstID }, "the first row drops at its boundary")
        XCTAssertTrue(vm.rows.contains { $0.id == secondID }, "the second row is not yet expired")
        XCTAssertEqual(vm.rows.count, 1)
        XCTAssertNotNil(vm.selectedID)
        XCTAssertTrue(vm.rows.contains { $0.id == vm.selectedID })
        XCTAssertEqual(spy.scheduledDates.count, 2, "the fire re-derived a new schedule for the next boundary")
        assertFireDate(spy.scheduledDates[1], equals: base.addingTimeInterval(100), "the new schedule targets the next earliest expiry")
    }

    // MARK: - 6. Every reload cancels and re-derives, tracking the freshest earliest expiry

    func testReloadRetargetsScheduleWhenRowSetChanges() async throws {
        let (vm, store, _, crypto, _, spy) = try makeVM()

        try await insertTextItem("far", expiresAt: base.addingTimeInterval(100), into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(spy.scheduledDates.count, 1)
        assertFireDate(spy.scheduledDates[0], equals: base.addingTimeInterval(100))
        XCTAssertEqual(spy.cancelCount, 0, "nothing to cancel yet")

        // A new, earlier-expiring row arrives; the next reload must retarget the schedule.
        try await insertTextItem("near", expiresAt: base.addingTimeInterval(40), into: store, crypto: crypto)
        await vm.reload()

        XCTAssertEqual(spy.cancelCount, 1, "the stale schedule was cancelled on re-derive")
        XCTAssertEqual(spy.scheduledDates.count, 2)
        assertFireDate(
            spy.scheduledDates[1],
            equals: base.addingTimeInterval(40),
            "the schedule now tracks the freshest earliest expiry"
        )
    }

    // MARK: - 7. A hidden panel runs no timer

    func testPanelDidHideCancelsPendingSchedule() async throws {
        // Idle auto-lock off (feature-05 arms it on hide through the same scheduler seam);
        // this case isolates the expiry-reload-cancellation contract, so it must not also
        // see the idle re-arm. The idle-lock arming is covered by HistoryPanelLockTests.
        var settings = AppSettings.default
        settings.idleLockSeconds = 0
        let (vm, store, _, crypto, _, spy) = try makeVM(settings: settings)

        try await insertTextItem("expiring", expiresAt: base.addingTimeInterval(50), into: store, crypto: crypto)
        await vm.reload()
        XCTAssertEqual(spy.scheduledDates.count, 1)
        XCTAssertTrue(spy.hasPending)

        vm.panelDidHide()

        XCTAssertEqual(spy.cancelCount, 1, "hiding cancels the pending expiry reload")
        XCTAssertFalse(spy.hasPending, "no timer survives a hidden panel")
        XCTAssertEqual(spy.scheduledDates.count, 1, "hide must not sneak in a re-schedule")
    }

    // MARK: - feature-03: an expiry fire re-runs an active search; the gate beats the index

    /// A `SearchIndexing` pinned to always return one id (settable after construction so
    /// the VM can be built before the row's id is known), so the content half always
    /// "claims" the expiring row. The intersection with the re-gated `allRows` is what
    /// must drop it at the boundary, not the index. `@MainActor`/`@unchecked Sendable`:
    /// all access is on the MainActor where the searchTask awaits it.
    @MainActor
    private final class PinnedSearchIndex: SearchIndexing, @unchecked Sendable {
        var always: UUID?
        func add(id: UUID, text: String) async {}
        func remove(ids: [UUID]) async {}
        func matchingIDs(for needle: String) async -> Set<UUID>? { always.map { [$0] } }
    }

    // An active content search keeps showing a TTL row only while the gated recent(now:)
    // still returns it. When the clock crosses the boundary and fix-03's scheduled reload
    // fires, the row drops from `allRows`, so the intersection drops it from the search
    // results too, EVEN THOUGH the index still claims its id. The gate beats the index.
    func testExpiryFireDropsRowFromActiveSearch() async throws {
        let index = PinnedSearchIndex()
        let (vm, store, _, crypto, clock, spy) = try makeVM(searchIndex: index)

        let expiringID = try await insertTextItem("expiring match", expiresAt: base.addingTimeInterval(50), into: store, crypto: crypto)
        index.always = expiringID   // the index now permanently "claims" the expiring row

        await vm.reload()
        // Run an active search: the index claims the expiring row, so it shows.
        vm.refilter(searchText: "match", filter: .all)
        await vm.searchTask?.value
        XCTAssertEqual(vm.rows.map(\.id), [expiringID], "at base the searched row is visible (index claims it, gate allows it)")

        // Cross the TTL boundary and let the scheduled reload run: recent(now:) re-gates
        // allRows (the row is gone), then refilter re-runs the active search against it.
        clock.now = base.addingTimeInterval(51)
        await spy.fire()
        await vm.searchTask?.value

        XCTAssertFalse(vm.rows.contains { $0.id == expiringID },
                       "the expired row drops from active search results, even though the index still returns its id")
        XCTAssertTrue(vm.rows.isEmpty, "nothing else matched; the searched-and-expired row is simply gone")
    }

    // MARK: - 8. ui-05: a scheduled expiry fire must not leave the expired row's detail in the pane

    func testExpiryFireClearsDetailOfExpiredRow() async throws {
        // Default settings have the preview pane ON, so the selection drives a detail load.
        let (vm, store, _, crypto, clock, spy) = try makeVM()
        XCTAssertTrue(vm.settings.previewPaneEnabled, "the pane is on by default; the detail follows the selection")

        let expiringID = try await insertTextItem("expiring secret body", expiresAt: base.addingTimeInterval(50), into: store, crypto: crypto)
        let foreverID = try await insertTextItem("forever", into: store, crypto: crypto)

        await vm.reload()
        vm.select(expiringID)
        await vm.detailTask?.value
        XCTAssertEqual(vm.detail?.id, expiringID, "precondition: the expiring row's detail is loaded")
        XCTAssertEqual(vm.rows.count, 2, "at base the TTL row is still visible (clock-threading proof)")

        // Step past the boundary and let fix-03's scheduled reload run: refilter re-points
        // the selection off the dropped row, the selectedID didSet re-targets the detail.
        clock.now = base.addingTimeInterval(51)
        await spy.fire()
        await vm.detailTask?.value

        XCTAssertFalse(vm.rows.contains { $0.id == expiringID }, "the expired row is gone from the panel")
        XCTAssertNotEqual(vm.detail?.id, expiringID, "the expired row's plaintext detail must not linger")
        if let detail = vm.detail {
            XCTAssertEqual(detail.id, foreverID, "the detail re-targets to the surviving selected row")
            XCTAssertTrue(vm.rows.contains { $0.id == detail.id }, "the detail points at a visible row")
        }
    }
}
#endif
