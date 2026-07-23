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

/// ui-19 (Settings ▸ Logs). The headless contract: `LogsViewModel` loads the metadata-only feed,
/// filters it client-side, and groups `.notice` rows into per-notice threads keyed by the
/// `LogEntry.noticeID` column (feature-16), deriving a four-state lifecycle pill + a used-action
/// overlay. The actual render, the NSSavePanel, and a live dispatch are the user's live pass; this
/// pins every pure decision the view renders. Metadata only: no test surfaces clipboard content,
/// because there is none to surface.
@MainActor
final class LogsViewModelTests: XCTestCase {

    // The exact LogStore message templates the pill/used derivation keys off (pinned so a store
    // wording change breaks a test rather than silently mis-classifying a transition).
    private let oversizeID = NoticeKind.oversizedImageSkipped.rawValue
    private func folderID() -> UUID { UUID() }
    private func folderNoticeID(_ id: UUID) -> String {
        UserNotice.watchedFolderAccessLostID(folderID: id)
    }

    private let base = Date(timeIntervalSince1970: 1_700_000_000)

    private func appEntry(
        level: LogLevel = .info, category: String = "capture",
        message: String, at: TimeInterval = 0
    ) -> LogEntry {
        LogEntry(timestamp: base.addingTimeInterval(at), level: level, category: category,
                 source: .app, message: message)
    }

    private func noticeEntry(
        kind: NoticeKind, noticeID: String, action: NoticeAction? = nil,
        level: LogLevel = .info, message: String, at: TimeInterval = 0
    ) -> LogEntry {
        LogEntry(timestamp: base.addingTimeInterval(at), level: level, category: "notice",
                 source: .notice, kind: kind, action: action, noticeID: noticeID, message: message)
    }

    private struct StubLogReading: LogReading {
        var entries: [LogEntry] = []
        func recent(limit: Int, source: LogSource?, minLevel: LogLevel?) async -> [LogEntry] { entries }
        func clear() async {}
        func export() async -> Data { Data("[]".utf8) }
    }

    private func makeVM(
        store: LogReading = StubLogReading(),
        live: @escaping () -> [NoticeEntry] = { [] },
        onNoticeAction: @escaping (NoticeAction, UserNotice) -> Void = { _, _ in },
        policy: LogRetentionPolicy = .debug
    ) -> LogsViewModel {
        LogsViewModel(store: store, live: live, onNoticeAction: onNoticeAction, policy: policy)
    }

    private func firstThread(in entries: [LogEntry], live: [NoticeEntry] = []) -> NoticeThread? {
        for item in LogsViewModel.buildTimeline(from: entries, live: live) {
            if case .notice(let thread) = item { return thread }
        }
        return nil
    }

    // MARK: - 1. Filter by source

    func testFilterBySourceNoticeVsApp() {
        let mixed = [
            appEntry(message: "Copied 4 bytes from VS Code · text", at: 2),
            noticeEntry(kind: .oversizedImageSkipped, noticeID: oversizeID, message: "Image skipped: over 5 MB cap", at: 1),
            appEntry(message: "Purged 12 expired clips", at: 0),
        ]
        XCTAssertEqual(LogsViewModel.filter(mixed, level: nil, source: .notice, search: "").map(\.source), [.notice])
        XCTAssertEqual(LogsViewModel.filter(mixed, level: nil, source: .app, search: "").map(\.source), [.app, .app])
        XCTAssertEqual(LogsViewModel.filter(mixed, level: nil, source: nil, search: "").count, 3)
    }

    // MARK: - 2. Filter by level narrows upward only

    func testFilterByLevelNarrowsUpwardOnly() {
        let entries = [
            appEntry(level: .error, message: "e", at: 3),
            appEntry(level: .warning, message: "w", at: 2),
            appEntry(level: .info, message: "i", at: 1),
        ]
        let warnAndUp = LogsViewModel.filter(entries, level: .warning, source: nil, search: "")
        XCTAssertEqual(Set(warnAndUp.map(\.message)), ["w", "e"], "info drops, warning/error stay")
        // The floor only narrows up: an .info filter keeps everything at/above .info. Nothing below
        // the build floor is ever present because feature-16 floors at the INSERT.
        XCTAssertEqual(LogsViewModel.filter(entries, level: .info, source: nil, search: "").count, 3)
    }

    // MARK: - 3. Search over message + category, case-insensitive

    func testSearchMatchesMessageAndCategoryCaseInsensitive() {
        let entries = [
            appEntry(category: "capture", message: "Copied 4 bytes from VS Code · text", at: 1),
            appEntry(category: "security", message: "Unlocked", at: 0),
        ]
        XCTAssertEqual(LogsViewModel.filter(entries, level: nil, source: nil, search: "vs code").map(\.message),
                       ["Copied 4 bytes from VS Code · text"], "matches the message, case-insensitive")
        XCTAssertEqual(LogsViewModel.filter(entries, level: nil, source: nil, search: "CAPTURE").count, 1,
                       "matches the category")
        XCTAssertTrue(LogsViewModel.filter(entries, level: nil, source: nil, search: "zzzzz").isEmpty,
                      "no false positives")
    }

    // MARK: - 4. App rows pass through one-for-one, newest-first

    func testAppRowsPassThroughOneForOne() {
        let entries = [
            appEntry(message: "third", at: 2),
            appEntry(message: "second", at: 1),
            appEntry(message: "first", at: 0),
        ]
        let timeline = LogsViewModel.buildTimeline(from: entries, live: [])
        XCTAssertEqual(timeline.count, 3, "no app row is grouped")
        let messages = timeline.compactMap { item -> String? in
            if case .app(let e) = item { return e.message }
            return nil
        }
        XCTAssertEqual(messages, ["third", "second", "first"], "newest-first, one-for-one")
    }

    // MARK: - 5. Notice transitions collapse into one thread

    func testNoticeTransitionsCollapseIntoOneThread() {
        let entries = [
            noticeEntry(kind: .oversizedImageSkipped, noticeID: oversizeID, action: .raiseLimit,
                        message: "Opened settings to raise the image cap", at: 2),
            noticeEntry(kind: .oversizedImageSkipped, noticeID: oversizeID,
                        message: "Snoozed notice: oversizedImageSkipped", at: 1),
            noticeEntry(kind: .oversizedImageSkipped, noticeID: oversizeID,
                        message: "Image skipped: over 5 MB cap", at: 0),
        ]
        let timeline = LogsViewModel.buildTimeline(from: entries, live: [])
        XCTAssertEqual(timeline.count, 1, "the three transitions collapse to ONE thread")
        guard case .notice(let thread)? = timeline.first else { return XCTFail("expected a notice thread") }
        XCTAssertEqual(thread.entries.count, 3, "the thread holds all three rows")
        XCTAssertEqual(thread.id, oversizeID)
    }

    // MARK: - 6. Two folders thread separately by noticeID

    func testTwoFoldersThreadSeparatelyByNoticeID() {
        let a = folderID(), b = folderID()
        let entries = [
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(a),
                        level: .warning, message: "Watched folder Desktop access lost", at: 1),
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(b),
                        level: .warning, message: "Watched folder Shots access lost", at: 0),
        ]
        let threads = LogsViewModel.buildTimeline(from: entries, live: []).compactMap { item -> NoticeThread? in
            if case .notice(let t) = item { return t }
            return nil
        }
        XCTAssertEqual(threads.count, 2, "two folder notices thread apart by their distinct noticeIDs")
        XCTAssertEqual(Set(threads.map(\.id)), [folderNoticeID(a), folderNoticeID(b)])
    }

    // The noticeID win over the old name-parse design: two folders sharing a DISPLAY NAME still
    // thread apart, because the noticeID carries the folder UUID, not the (collidable) name.
    func testSameNameDifferentFolderThreadApartByNoticeID() {
        let a = folderID(), b = folderID()
        let entries = [
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(a),
                        level: .warning, message: "Watched folder Screenshots access lost", at: 1),
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(b),
                        level: .warning, message: "Watched folder Screenshots access lost", at: 0),
        ]
        let threads = LogsViewModel.buildTimeline(from: entries, live: []).compactMap { item -> NoticeThread? in
            if case .notice(let t) = item { return t }
            return nil
        }
        XCTAssertEqual(threads.count, 2, "same display name, different folder -> two threads (noticeID, not name)")
    }

    // MARK: - 7. Pill is the newest transition

    func testPillIsNewestTransition() {
        func pillForNewest(_ message: String, action: NoticeAction? = nil) -> NoticeLogPill {
            LogsViewModel.pill(for: [
                noticeEntry(kind: .oversizedImageSkipped, noticeID: oversizeID, action: action, message: message, at: 1),
                noticeEntry(kind: .oversizedImageSkipped, noticeID: oversizeID, message: "Image skipped: over 5 MB cap", at: 0),
            ])
        }
        XCTAssertEqual(pillForNewest("Snoozed notice: oversizedImageSkipped"), .snoozed)
        XCTAssertEqual(pillForNewest("Closed notice: oversizedImageSkipped"), .closed)
        XCTAssertEqual(pillForNewest("Resolved notice: oversizedImageSkipped"), .resolved)
        XCTAssertEqual(pillForNewest("Muted notice (don't show again): oversizedImageSkipped"), .resolved)
        XCTAssertEqual(pillForNewest("Re-triggered: Image skipped: over 5 MB cap"), .active)
        // A functional action that leaves the notice live reads Active (the subsequent .resolved row,
        // when there is one, is what flips a real thread to Resolved).
        XCTAssertEqual(pillForNewest("Granted access to Desktop", action: .grantFolderAccess), .active)
        // Just the posted row -> Active.
        XCTAssertEqual(LogsViewModel.pill(for: [
            noticeEntry(kind: .oversizedImageSkipped, noticeID: oversizeID, message: "Image skipped: over 5 MB cap", at: 0)
        ]), .active)
    }

    // MARK: - 8. Used action: disabled, past-tense label, time

    func testUsedActionDisabledWithPastTenseAndTime() {
        let id = folderID()
        let actionTime: TimeInterval = 3
        let entries = [
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id), action: .stopWatchingFolder,
                        message: "Stopped watching Desktop", at: actionTime),
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id), level: .warning,
                        message: "Watched folder Desktop access lost", at: 0),
        ]
        guard let thread = firstThread(in: entries) else { return XCTFail("expected a thread") }
        XCTAssertEqual(thread.used[.stopWatchingFolder], base.addingTimeInterval(actionTime),
                       "the used map stamps the action with its time")
        let vm = makeVM()
        XCTAssertEqual(vm.state(for: .stopWatchingFolder, in: thread),
                       .used(label: "You stopped watching", at: base.addingTimeInterval(actionTime)))
    }

    // MARK: - 9. Unused action enabled only when live + actionable

    func testUnusedActionEnabledOnlyWhenLiveAndActionable() {
        let id = folderID()
        let entries = [
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id), level: .warning,
                        message: "Watched folder Desktop access lost", at: 0),
        ]
        let liveNotice = UserNotice.watchedFolderAccessLost(folderID: id, folderDisplayName: "Desktop")
        let live = [NoticeEntry(notice: liveNotice, state: .active)]

        guard let liveThread = firstThread(in: entries, live: live) else { return XCTFail("expected a thread") }
        XCTAssertEqual(makeVM().state(for: .grantFolderAccess, in: liveThread), .enabled,
                       "a live Active notice's unused action dispatches")

        // No live match -> the action no longer applies.
        guard let historicalThread = firstThread(in: entries, live: []) else { return XCTFail("expected a thread") }
        XCTAssertEqual(makeVM().state(for: .grantFolderAccess, in: historicalThread), .notApplicable,
                       "no live notice -> the action no longer applies")
    }

    // MARK: - 10. A resolved thread dims all functional actions

    func testResolvedThreadDimsAllFunctionalActions() {
        let id = folderID()
        let entries = [
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id),
                        message: "Resolved notice: watchedFolderAccessLost", at: 2),
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id), action: .grantFolderAccess,
                        message: "Granted access to Desktop", at: 1),
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id), level: .warning,
                        message: "Watched folder Desktop access lost", at: 0),
        ]
        guard let thread = firstThread(in: entries, live: []) else { return XCTFail("expected a thread") }
        XCTAssertEqual(thread.pill, .resolved)
        let vm = makeVM()
        // grantFolderAccess WAS used, so it's .used; the other functional actions no longer apply.
        XCTAssertEqual(vm.state(for: .stopWatchingFolder, in: thread), .notApplicable)
        XCTAssertEqual(vm.state(for: .disableFolderWatching, in: thread), .notApplicable)
    }

    // MARK: - 11. Past-tense label map

    func testPastTenseLabelMap() {
        XCTAssertEqual(noticeActionPastTenseLabel(for: .stopWatchingFolder), "You stopped watching")
        XCTAssertEqual(noticeActionPastTenseLabel(for: .grantFolderAccess), "You granted access")
        XCTAssertEqual(noticeActionPastTenseLabel(for: .disableFolderWatching), "You turned off folder watching")
        XCTAssertEqual(noticeActionPastTenseLabel(for: .disableCapture), "You disabled capture")
        XCTAssertEqual(noticeActionPastTenseLabel(for: .raiseLimit), "You raised the limit")
        XCTAssertEqual(noticeActionPastTenseLabel(for: .suppressAdvisory), "Muted")
        XCTAssertEqual(noticeActionPastTenseLabel(for: .later), "Snoozed")
        XCTAssertEqual(noticeActionPastTenseLabel(for: .dismiss), "Closed")
    }

    // MARK: - 12. The headline is the posted message verbatim (no parsing)

    func testHeadlineIsPostedMessageVerbatim() {
        let id = folderID()
        let entries = [
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id),
                        message: "Snoozed notice: watchedFolderAccessLost", at: 1),
            noticeEntry(kind: .watchedFolderAccessLost, noticeID: folderNoticeID(id), level: .warning,
                        message: "Watched folder Desktop access lost", at: 0),
        ]
        guard let thread = firstThread(in: entries) else { return XCTFail("expected a thread") }
        XCTAssertEqual(thread.headline, "Watched folder Desktop access lost",
                       "the headline uses the posted metadata message verbatim, even when a newer transition exists")
    }

    // MARK: - 13. Debug level segment/badge is DEBUG-only

    func testDebugLevelSegmentVisibleOnlyUnderDebugPolicy() {
        XCTAssertTrue(makeVM(policy: .debug).showsDebugLevel)
        XCTAssertFalse(makeVM(policy: .release).showsDebugLevel)
    }

    // MARK: - 14. Footer retention text + build chip from the policy

    func testFooterRetentionTextFromPolicy() {
        XCTAssertEqual(LogsViewModel.retentionText(for: .debug), "Keeping last 2,000 entries · 90 days · all levels")
        XCTAssertEqual(LogsViewModel.retentionText(for: .release), "Keeping last 500 entries · 30 days · Info and up")
        XCTAssertEqual(LogsViewModel.buildChipText(for: .debug), "DEBUG")
        XCTAssertEqual(LogsViewModel.buildChipText(for: .release), "RELEASE")
    }

    // MARK: - 15. Load populates newest-first (store-backed)

    func testLoadPopulatesNewestFirst() async throws {
        let log = try makeStore()
        await log.append(appEntry(message: "first", at: 0))
        await log.append(appEntry(message: "second", at: 1))
        await log.append(appEntry(message: "third", at: 2))
        let vm = makeVM(store: log)
        vm.onAppear()
        await vm.loadTask?.value
        XCTAssertEqual(vm.entries.map(\.message), ["third", "second", "first"])
    }

    // MARK: - 16. Clear empties the timeline (store-backed)

    func testClearEmptiesTheTimeline() async throws {
        let log = try makeStore()
        await log.append(appEntry(message: "a", at: 0))
        await log.append(appEntry(message: "b", at: 1))
        let vm = makeVM(store: log)
        vm.onAppear()
        await vm.loadTask?.value
        XCTAssertEqual(vm.entries.count, 2)

        vm.clear()
        await vm.loadTask?.value
        XCTAssertTrue(vm.entries.isEmpty, "clear() empties the feed and adds no 'cleared' row")
        XCTAssertTrue(vm.timeline.isEmpty)
    }

    // MARK: - 17. Export is metadata-only JSON (release blocker)

    func testExportReturnsMetadataJSONWithNoContentSubstring() async throws {
        let log = try makeStore()
        let secret = "ghp_" + String(repeating: "Z", count: 36)
        await log.append(appEntry(level: .info, category: "capture",
                                  message: "Copied 40 bytes from VS Code · credential", at: 0))
        await log.append(noticeEntry(kind: .watchedFolderAccessLost,
                                     noticeID: folderNoticeID(folderID()), level: .warning,
                                     message: "Watched folder Desktop access lost", at: 1))
        let vm = makeVM(store: log)
        let data = await vm.exportData()
        let blob = String(decoding: data, as: UTF8.self)
        XCTAssertFalse(blob.isEmpty)
        XCTAssertFalse(blob.contains(secret), "the export must never contain a secret/content")
        XCTAssertTrue(blob.contains("Copied 40 bytes from VS Code · credential"), "metadata line is present")

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let decoded = try? decoder.decode([LogEntry].self, from: data)
        XCTAssertEqual(decoded?.count, 2, "export round-trips back to LogEntry")
    }

    // MARK: - 18. Dispatch forwards the LIVE notice and reloads

    func testDispatchForwardsLiveNoticeAndReloads() async throws {
        let id = folderID()
        let liveNotice = UserNotice.watchedFolderAccessLost(folderID: id, folderDisplayName: "Desktop")
        var dispatched: [(action: NoticeAction, notice: UserNotice)] = []
        let vm = makeVM(store: StubLogReading(),
                        live: { [NoticeEntry(notice: liveNotice, state: .active)] },
                        onNoticeAction: { action, notice in dispatched.append((action, notice)) })

        vm.dispatch(.stopWatchingFolder, on: liveNotice)
        await vm.loadTask?.value

        XCTAssertEqual(dispatched.count, 1)
        XCTAssertEqual(dispatched.first?.action, .stopWatchingFolder)
        // The dispatched notice is the LIVE one, carrying the real folder detail/UUID.
        if case .watchedFolderAccessLost(let dispatchedID, _)? = dispatched.first?.notice.detail {
            XCTAssertEqual(dispatchedID, id, "dispatch forwards the live notice's real folder id")
        } else {
            XCTFail("expected a watched-folder notice with real detail")
        }
        XCTAssertTrue(vm.entries.isEmpty, "dispatch reloads (the stub store is empty)")
    }

    // MARK: - 19. Same-timestamp collision pills Resolved, never Active (fix-07, store-backed)

    // The fix-06 symptom (assert-time red against the current id tiebreak): a disable path emits
    // `.action` then `.resolved` synchronously, so both rows can share an identical timestamp. The
    // pill must read the LATER-inserted `.resolved` row. The ids are crafted so the old id-only
    // tiebreak (in both the store fetch and `newestEntry`) picks the ACTION row as "newest" — its
    // uuidString is the larger — and `pill(for:)` would wrongly read `.active`. The rowid tiebreak
    // makes the later-inserted resolved row newest, so the pill reads `.resolved`.
    func testPillReadsResolvedOnTimestampCollisionStoreBacked() async throws {
        let log = try makeStore()
        let id = folderID()
        let noticeID = folderNoticeID(id)
        let ts = base   // identical timestamp for both transitions
        let actionID = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!   // larger uuidString
        let resolvedID = UUID(uuidString: "00000000-0000-0000-0000-000000000001")! // smaller uuidString
        // fix-06 order: the functional action first, then the .resolved row, back to back.
        await log.append(LogEntry(id: actionID, timestamp: ts, level: .info, category: "notice",
                                  source: .notice, kind: .watchedFolderAccessLost, action: .grantFolderAccess,
                                  noticeID: noticeID, message: "Granted access to Desktop"))
        await log.append(LogEntry(id: resolvedID, timestamp: ts, level: .info, category: "notice",
                                  source: .notice, kind: .watchedFolderAccessLost,
                                  noticeID: noticeID, message: "Resolved notice: watchedFolderAccessLost"))
        let entries = await log.recent()
        XCTAssertEqual(LogsViewModel.pill(for: entries), .resolved,
                       "an action-then-resolved pair with identical timestamps pills Resolved, never Active")
        guard let thread = firstThread(in: entries) else { return XCTFail("expected a notice thread") }
        XCTAssertEqual(thread.pill, .resolved, "the timeline thread's pill flips to Resolved on the collision")
    }

    // MARK: - 20. newestEntry/pill tiebreak on rowid over id (fix-07, compile-time red, new API)

    // Isolates the view-model tiebreak from the store: two in-memory rows with the SAME timestamp,
    // where the action row has the LARGER id (it would win the old id compare) but the LOWER rowid,
    // and the resolved row has the smaller id but the HIGHER rowid. rowid must win, so the resolved
    // row is newest and the pill reads Resolved. References the new `rowid:` initializer, so this does
    // not compile until GREEN adds the field.
    func testNewestEntryTiebreaksOnRowidOverId() {
        let ts = base
        let action = LogEntry(id: UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!,
                              timestamp: ts, level: .info, category: "notice", source: .notice,
                              kind: .watchedFolderAccessLost, action: .grantFolderAccess,
                              noticeID: "n", message: "Granted access to Desktop", rowid: 1)
        let resolved = LogEntry(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                timestamp: ts, level: .info, category: "notice", source: .notice,
                                kind: .watchedFolderAccessLost,
                                noticeID: "n", message: "Resolved notice: watchedFolderAccessLost", rowid: 2)
        XCTAssertEqual(LogsViewModel.pill(for: [action, resolved]), .resolved,
                       "the higher-rowid (later-inserted) resolved row is newest, even though its id sorts lower")
    }

    // MARK: - 21. buildTimeline: timestamp is primary, rowid is the same-timestamp tiebreak (fix-07)

    // `buildTimeline` re-sorts its own input (it does not trust the store's order), so its 3-tier
    // comparator needs its own pin. Three app rows: the newest-timestamp row carries the LOWEST rowid
    // (1) and the smallest id, so it can only sort first if timestamp beats both rowid and id. The two
    // same-timestamp rows have rowid and id DISAGREE (the higher-rowid row has the smaller id), so they
    // can only order rowid-first, never id-first. Guards a reorder of the comparator's tiers.
    func testBuildTimelineTimestampPrimaryThenRowidTiebreak() {
        let big = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!   // largest uuidString
        let mid = UUID(uuidString: "88888888-8888-8888-8888-888888888888")!
        let small = UUID(uuidString: "00000000-0000-0000-0000-000000000001")! // smallest uuidString
        let entries = [
            LogEntry(id: small, timestamp: base.addingTimeInterval(10), level: .info, category: "capture",
                     source: .app, message: "later-ts-lowest-rowid", rowid: 1),
            LogEntry(id: big, timestamp: base, level: .info, category: "capture",
                     source: .app, message: "same-ts-bigid-lowrowid", rowid: 5),
            LogEntry(id: mid, timestamp: base, level: .info, category: "capture",
                     source: .app, message: "same-ts-midid-highrowid", rowid: 9),
        ]
        let messages = LogsViewModel.buildTimeline(from: entries, live: []).compactMap { item -> String? in
            if case .app(let e) = item { return e.message }
            return nil
        }
        XCTAssertEqual(messages, ["later-ts-lowest-rowid", "same-ts-midid-highrowid", "same-ts-bigid-lowrowid"],
                       "timestamp DESC first (lowest rowid still wins), then rowid DESC within the collision, never id")
    }

    // MARK: - 22. buildTimeline: a mixed present/nil rowid pair falls back to the id compare (fix-07)

    // GREEN implemented: when EITHER side lacks a rowid (an in-memory entry mixed with a fetched one),
    // the comparator ignores rowid entirely and falls back to id.uuidString. Pin that: the nil-rowid
    // row carries the LARGER id, the present-rowid row carries a real rowid (500) and the smaller id.
    // id decides, so the nil-rowid/larger-id row sorts first; the present 500 must NOT dominate the nil.
    func testBuildTimelineMixedRowidAndNilFallsBackToId() {
        let big = UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!
        let small = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        let entries = [
            LogEntry(id: big, timestamp: base, level: .info, category: "capture",
                     source: .app, message: "nil-rowid-larger-id", rowid: nil),
            LogEntry(id: small, timestamp: base, level: .info, category: "capture",
                     source: .app, message: "present-rowid-smaller-id", rowid: 500),
        ]
        let messages = LogsViewModel.buildTimeline(from: entries, live: []).compactMap { item -> String? in
            if case .app(let e) = item { return e.message }
            return nil
        }
        XCTAssertEqual(messages, ["nil-rowid-larger-id", "present-rowid-smaller-id"],
                       "with one rowid absent the comparator falls to id.uuidString; the present rowid does not dominate the nil")
    }

    // MARK: - 23. newestEntry: a mixed present/nil rowid pair falls back to the id compare (fix-07)

    // The `newestEntry`/`pill` mirror of test 22 (the max(by:) path). Same timestamp, the resolved
    // row has a nil rowid and the LARGER id, the action row has a real rowid (999) and the smaller id.
    // id-fallback makes the larger-id resolved row newest -> pill Resolved; if the present 999 wrongly
    // dominated the nil, the action row would win -> Active.
    func testNewestEntryMixedRowidAndNilFallsBackToId() {
        let resolved = LogEntry(id: UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!,
                                timestamp: base, level: .info, category: "notice", source: .notice,
                                kind: .watchedFolderAccessLost,
                                noticeID: "n", message: "Resolved notice: watchedFolderAccessLost", rowid: nil)
        let action = LogEntry(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                              timestamp: base, level: .info, category: "notice", source: .notice,
                              kind: .watchedFolderAccessLost, action: .grantFolderAccess,
                              noticeID: "n", message: "Granted access to Desktop", rowid: 999)
        XCTAssertEqual(LogsViewModel.pill(for: [resolved, action]), .resolved,
                       "one rowid absent -> id.uuidString decides newest; the present rowid does not dominate the nil")
    }

    // MARK: - 24. newestEntry: timestamp is primary over rowid (fix-07)

    // The `newestEntry` mirror of the store-level timestamp-primary pin. The resolved row has the LATER
    // timestamp but the LOWER rowid and the smaller id; it must still read as newest, so the pill is
    // Resolved. A rowid-first (or id-first) regression would pick the earlier action row -> Active.
    func testNewestEntryTimestampPrimaryOverRowid() {
        let resolved = LogEntry(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                                timestamp: base.addingTimeInterval(5), level: .info, category: "notice",
                                source: .notice, kind: .watchedFolderAccessLost,
                                noticeID: "n", message: "Resolved notice: watchedFolderAccessLost", rowid: 1)
        let action = LogEntry(id: UUID(uuidString: "FFFFFFFF-FFFF-FFFF-FFFF-FFFFFFFFFFFF")!,
                              timestamp: base, level: .info, category: "notice", source: .notice,
                              kind: .watchedFolderAccessLost, action: .grantFolderAccess,
                              noticeID: "n", message: "Granted access to Desktop", rowid: 9)
        XCTAssertEqual(LogsViewModel.pill(for: [resolved, action]), .resolved,
                       "the later-timestamp row is newest even with the lower rowid and smaller id")
    }

    // MARK: - METADATA ONLY (structural)

    // A LogEntry has no content field, by construction: the VM can only ever surface metadata. This
    // pins the absence so a future content column can't quietly reach the Logs view.
    func testLogEntryCarriesNoContentField() {
        let entry = appEntry(message: "Copied 4 bytes from VS Code · text")
        let fields = Set(Mirror(reflecting: entry).children.compactMap(\.label))
        XCTAssertEqual(fields, ["id", "timestamp", "level", "category", "source", "kind", "action", "noticeID", "message", "rowid"])
        for banned in ["content", "payload", "plaintext", "preview"] {
            XCTAssertFalse(fields.contains(banned), "LogEntry must not carry a \(banned) field")
        }
    }

    // MARK: - Store harness (real LogStore over an in-memory ClipStore, the feature-16 harness)

    private func makeStore() throws -> LogStore {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let clip = try ClipStore(databasePath: ":memory:", crypto: crypto)
        return LogStore(dbQueue: clip.dbQueue, policy: .debug)
    }
}
#endif
