// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// Rides the ClipStoreTestCase harness: the shared in-memory `store.dbQueue` already has the
/// `app_log` table from the v3 migration, so `LogStore(dbQueue:policy:now:)` reads/writes it.
final class LogStoreTests: ClipStoreTestCase {
    private func makeEntry(
        level: LogLevel = .info,
        category: String = "capture",
        source: LogSource = .app,
        message: String = "line",
        timestamp: Date = Date()
    ) -> LogEntry {
        LogEntry(timestamp: timestamp, level: level, category: category, source: source, message: message)
    }

    // MARK: Migration

    // A fresh DB reports v1/v2/v3/v4/v5/v6 applied this launch (AppDelegate logs one line each),
    // and the v3 app_log table is usable.
    func testV3MigrationReportedAndTableUsable() async {
        XCTAssertEqual(store.appliedMigrationsThisLaunch, ["v1", "v2", "v3", "v4", "v5", "v6"])
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        await log.append(makeEntry(message: "after migration"))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["after migration"], "the v3 app_log table accepts writes")
    }

    // MARK: The level floor (build-independent, injected policy)

    // Test 6: a .debug entry persists under the injected .debug policy.
    func testDebugEntryPersistsUnderDebugPolicy() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        await log.append(makeEntry(level: .debug, message: "verbose"))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["verbose"])
    }

    // Test 7 (RELEASE BLOCKER, build-independent): the SAME .debug entry is dropped at write under
    // the injected .release policy. Runs regardless of the test build because the policy is injected,
    // not read from #if DEBUG.
    func testDebugEntryDroppedUnderReleasePolicy() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .release)
        await log.append(makeEntry(level: .debug, message: "verbose"))
        let recent = await log.recent()
        XCTAssertTrue(recent.isEmpty, "a .debug entry must be dropped at write under the release floor")
    }

    // Test 8: .info / .warning / .error all persist under .release.
    func testInfoAndAbovePersistUnderReleasePolicy() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .release)
        await log.append(makeEntry(level: .info, message: "i"))
        await log.append(makeEntry(level: .warning, message: "w"))
        await log.append(makeEntry(level: .error, message: "e"))
        let recent = await log.recent()
        XCTAssertEqual(Set(recent.map(\.message)), ["i", "w", "e"])
    }

    // MARK: Retention ring-buffer (injected clock)

    // Test 10: purge drops entries older than maxAge; clock injected, zero sleeps.
    func testPurgeDropsEntriesOlderThanMaxAge() async {
        let policy = LogRetentionPolicy(maxEntries: 1000, maxAge: 30 * 86_400, minLevel: .debug)
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let log = LogStore(dbQueue: store.dbQueue, policy: policy)
        await log.append(makeEntry(message: "old", timestamp: now.addingTimeInterval(-100 * 86_400)))
        await log.append(makeEntry(message: "fresh", timestamp: now.addingTimeInterval(-1 * 86_400)))
        await log.purge(now: now)
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["fresh"], "only the entry within maxAge survives")
    }

    // Test 11: purge trims to maxEntries, newest first.
    func testPurgeTrimsToMaxEntriesNewestFirst() async {
        let policy = LogRetentionPolicy(maxEntries: 3, maxAge: 30 * 86_400, minLevel: .debug)
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let log = LogStore(dbQueue: store.dbQueue, policy: policy)
        for i in 0..<5 {
            await log.append(makeEntry(message: "e\(i)", timestamp: now.addingTimeInterval(Double(i))))
        }
        await log.purge(now: now.addingTimeInterval(10))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["e4", "e3", "e2"], "the 3 newest survive; the oldest 2 are gone")
    }

    // Test 12: recent() is newest-first.
    func testRecentIsNewestFirst() async {
        let now = Date(timeIntervalSince1970: 1_000_000_000)
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        await log.append(makeEntry(message: "first", timestamp: now))
        await log.append(makeEntry(message: "second", timestamp: now.addingTimeInterval(1)))
        await log.append(makeEntry(message: "third", timestamp: now.addingTimeInterval(2)))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["third", "second", "first"])
    }

    // MARK: Deterministic same-timestamp ordering (fix-07)

    // fix-07 (assert-time red against the current `id DESC` tiebreak): two rows sharing an IDENTICAL
    // timestamp must order newest-first by INSERTION (the rowid), not by the random `id`. The ids are
    // crafted so the old `ORDER BY timestamp DESC, id DESC` deterministically returns the WRONG order
    // (the first-inserted row has the larger uuidString, so `id DESC` puts it first). With the rowid
    // tiebreak the later-inserted "second-inserted" row wins.
    func testFetchOrdersSameTimestampByInsertionNewestFirst() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        let ts = Date(timeIntervalSince1970: 1_700_000_000)   // identical stamp for both rows
        let firstID = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!   // larger uuidString
        let secondID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")! // smaller uuidString
        await log.append(LogEntry(id: firstID, timestamp: ts, level: .info, category: "capture",
                                  source: .app, message: "first-inserted"))
        await log.append(LogEntry(id: secondID, timestamp: ts, level: .info, category: "capture",
                                  source: .app, message: "second-inserted"))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["second-inserted", "first-inserted"],
                       "same-timestamp rows order newest-first by insertion (rowid), not by random id")
    }

    // fix-07 (assert-time red): purge keeps the newest maxEntries. On a same-timestamp batch that must
    // be the LATER-inserted rows. The ids are crafted so the old `id DESC` keep-set retains the two
    // largest uuidStrings, which here are the two OLDEST-inserted rows — the wrong ones. The rowid
    // tiebreak keeps e2 and e1 (the later inserts) and drops e0.
    func testPurgeKeepsLaterInsertedRowsOnTimestampCollision() async {
        let policy = LogRetentionPolicy(maxEntries: 2, maxAge: 30 * 86_400, minLevel: .debug)
        let log = LogStore(dbQueue: store.dbQueue, policy: policy)
        let ts = Date(timeIntervalSince1970: 1_700_000_000)   // identical stamp for all three rows
        let e0 = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!   // largest id, oldest insert
        let e1 = UUID(uuidString: "88888888-8888-8888-8888-888888888888")!   // middle
        let e2 = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!   // smallest id, newest insert
        await log.append(LogEntry(id: e0, timestamp: ts, level: .info, category: "capture", source: .app, message: "e0"))
        await log.append(LogEntry(id: e1, timestamp: ts, level: .info, category: "capture", source: .app, message: "e1"))
        await log.append(LogEntry(id: e2, timestamp: ts, level: .info, category: "capture", source: .app, message: "e2"))
        await log.purge(now: ts.addingTimeInterval(1))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["e2", "e1"],
                       "a same-timestamp batch keeps the later-inserted rows (rowid), newest-first")
    }

    // fix-07 (compile-time red, new API): rowid is a FETCH-ONLY field. A row mapper can carry it, but
    // it must NEVER be encoded (it is a DB artifact, not part of the export/persistence shape), and a
    // persisted-format blob that has no rowid key decodes to a nil rowid (back-compat with existing
    // export JSON). This references the new `LogEntry.rowid` field/initializer, so it does not compile
    // until GREEN adds it.
    func testRowidIsFetchOnlyNotEncodedAndDecodesNil() throws {
        let entry = LogEntry(id: UUID(), timestamp: Date(timeIntervalSince1970: 1_700_000_000),
                             level: .info, category: "capture", source: .app,
                             message: "line", rowid: 99)
        XCTAssertEqual(entry.rowid, 99, "the row mapper can carry a rowid on a fetched entry")

        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(entry)
        let json = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(json.contains("rowid"), "rowid is a DB artifact: never persisted to the export JSON")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try decoder.decode(LogEntry.self, from: data)
        XCTAssertNil(decoded.rowid, "decoding a persisted-format blob (no rowid key) yields nil rowid (back-compat)")
        XCTAssertEqual(decoded.id, entry.id, "the rest of the entry round-trips unchanged")
        XCTAssertEqual(decoded.message, "line")
    }

    // fix-07 coverage: rowid is only the TIEBREAK. A later timestamp must win even when it carries the
    // LOWER rowid (the later-stamped row was inserted FIRST, so rowid 1). This forces `timestamp DESC`
    // to stay the primary key ahead of `rowid DESC`; a regression that ordered by rowid alone would
    // put the earlier-timestamp/higher-rowid row first.
    func testFetchOrdersByTimestampBeforeRowidWhenTheyConflict() async {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        await log.append(makeEntry(message: "later-ts-lower-rowid", timestamp: base.addingTimeInterval(10)))
        await log.append(makeEntry(message: "earlier-ts-higher-rowid", timestamp: base))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["later-ts-lower-rowid", "earlier-ts-higher-rowid"],
                       "timestamp DESC is primary: the later-stamped row wins despite its lower rowid")
    }

    // fix-07 coverage: the purge keep-set uses the SAME (timestamp DESC, rowid DESC) ordering as the
    // fetch, but it is a separate SQL string. Two same-timestamp groups, maxEntries=3, cuts INSIDE the
    // earlier group: the two later-timestamp rows survive (even the one with rowid 1, the lowest of
    // all four) and only the higher rowid of the earlier group survives, so the surviving-but-oldest
    // earlier row (E1, rowid 3) is dropped even though its rowid beats both later rows. Pins both
    // timestamp-primary in the keep-set and the cross-group cut boundary.
    func testPurgeKeepSetOrdersByTimestampBeforeRowidAcrossGroups() async {
        let base = Date(timeIntervalSince1970: 1_700_000_000)
        let policy = LogRetentionPolicy(maxEntries: 3, maxAge: 30 * 86_400, minLevel: .debug)
        let log = LogStore(dbQueue: store.dbQueue, policy: policy)
        await log.append(makeEntry(message: "L1", timestamp: base.addingTimeInterval(10)))   // rowid 1
        await log.append(makeEntry(message: "L2", timestamp: base.addingTimeInterval(10)))   // rowid 2
        await log.append(makeEntry(message: "E1", timestamp: base))                          // rowid 3
        await log.append(makeEntry(message: "E2", timestamp: base))                          // rowid 4
        await log.purge(now: base.addingTimeInterval(20))
        let recent = await log.recent()
        XCTAssertEqual(recent.map(\.message), ["L2", "L1", "E2"],
                       "keep the 3 newest by (timestamp DESC, rowid DESC): E1 drops even though rowid 3 > L1's rowid 1")
    }

    // MARK: Store hygiene

    // Test 20: clear() empties the store.
    func testClearEmptiesTheStore() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        await log.append(makeEntry(message: "a"))
        await log.append(makeEntry(message: "b"))
        await log.clear()
        let recent = await log.recent()
        XCTAssertTrue(recent.isEmpty, "clear() leaves no rows and adds no 'cleared' entry")
    }

    // Test 21: recent(source:) / recent(minLevel:) back ui-19's filters.
    func testRecentFiltersBySourceAndLevel() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        await log.append(makeEntry(level: .info, source: .app, message: "app-info"))
        await log.append(makeEntry(level: .warning, source: .app, message: "app-warn"))
        await log.append(LogEntry(timestamp: Date(), level: .info, category: "notice",
                                  source: .notice, kind: .oversizedImageSkipped, message: "notice-info"))

        let notices = await log.recent(source: .notice)
        XCTAssertEqual(notices.map(\.message), ["notice-info"], "source filter returns only notice rows")

        let warnAndUp = await log.recent(minLevel: .warning)
        XCTAssertEqual(warnAndUp.map(\.message), ["app-warn"], "minLevel filter returns only >= warning")
    }

    // An app-source line (e.g. a capture) carries no notice id; noticeID is notice-rows only.
    func testAppActionEntryHasNilNoticeID() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        await log.append(makeEntry(category: "capture", message: "Copied 40 bytes from VS Code"))
        let row = await log.recent().first
        XCTAssertEqual(row?.source, .app)
        XCTAssertNil(row?.noticeID, "an app-source row threads on nothing")
    }

    // MARK: Export (release blocker: metadata only)

    // Test 5: export() round-trips the entries (newest first) and the blob carries no payload/secret.
    func testExportIsMetadataOnly() async {
        let log = LogStore(dbQueue: store.dbQueue, policy: .debug)
        let secret = "ghp_" + String(repeating: "Z", count: 36)
        // A capture-shaped line (the kind the coordinator emits) + a notice line. Neither carries
        // the secret: the message is built from shape metadata only.
        await log.append(makeEntry(level: .info, category: "capture", message: "Copied 40 bytes from VS Code · credential"))
        await log.append(LogEntry(timestamp: Date(), level: .warning, category: "notice",
                                  source: .notice, kind: .watchedFolderAccessLost,
                                  message: "Watched folder Desktop access lost"))
        let data = await log.export()
        let blob = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(blob.contains(secret), "the export must never contain a secret")
        XCTAssertTrue(blob.contains("Copied 40 bytes from VS Code · credential"))

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601   // matches export()'s encoder strategy
        let decoded = try? decoder.decode([LogEntry].self, from: data)
        XCTAssertEqual(decoded?.count, 2, "export round-trips back to LogEntry")
        XCTAssertEqual(decoded?.first?.category, "notice", "export is newest-first")
    }
}
