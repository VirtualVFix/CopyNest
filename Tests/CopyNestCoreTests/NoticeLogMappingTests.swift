// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The onLog -> LogEntry mapping, driven through a real LogStore + recent(). The notice path is
/// metadata-only by construction (UserNotice has no content field); these pin the level, message,
/// and action token per transition.
final class NoticeLogMappingTests: ClipStoreTestCase {
    private func makeLog() -> LogStore { LogStore(dbQueue: store.dbQueue, policy: .debug) }

    private let folder = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Desktop")
    private let oversize = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024, sourceApp: "Shottr")

    // Test 3: every persisted message/kind/action is metadata (folder display name, cap bytes, kind
    // raw value) - never content.
    func testNoticeLogEntryCarriesMetadataOnly() async {
        let log = makeLog()
        await log.append(NoticeLogEvent(notice: folder, transition: .posted))
        await log.append(NoticeLogEvent(notice: oversize, transition: .posted))
        let recent = await log.recent()

        let folderRow = recent.first { $0.kind == .watchedFolderAccessLost }
        XCTAssertEqual(folderRow?.message, "Watched folder Desktop access lost")
        XCTAssertEqual(folderRow?.source, .notice)

        let oversizeRow = recent.first { $0.kind == .oversizedImageSkipped }
        XCTAssertEqual(oversizeRow?.message, "Image skipped: over 10 MB cap from Shottr")
    }

    // Test 13: each transition maps to a distinct entry with the expected level, message, and (for
    // an action) the action token.
    func testEachTransitionMapsToADistinctEntry() async {
        let log = makeLog()
        let events: [NoticeLogEvent] = [
            .init(notice: folder, transition: .posted),
            .init(notice: folder, transition: .reTriggered),
            .init(notice: folder, transition: .opened),
            .init(notice: oversize, transition: .snoozed),
            .init(notice: oversize, transition: .closed),
            .init(notice: oversize, transition: .suppressed),
            .init(notice: folder, transition: .resolved),
            .init(notice: folder, transition: .action(.stopWatchingFolder)),
        ]
        for event in events { await log.append(event) }
        let recent = await log.recent()
        let byMessage = Dictionary(grouping: recent, by: \.message).mapValues { $0.first! }

        XCTAssertEqual(byMessage["Watched folder Desktop access lost"]?.level, .warning)
        XCTAssertEqual(byMessage["Re-triggered: Watched folder Desktop access lost"]?.level, .warning)
        XCTAssertEqual(byMessage["Opened notice: watchedFolderAccessLost"]?.level, .debug)
        XCTAssertEqual(byMessage["Snoozed notice: oversizedImageSkipped"]?.level, .info)
        XCTAssertEqual(byMessage["Closed notice: oversizedImageSkipped"]?.level, .info)
        XCTAssertEqual(byMessage["Muted notice (don't show again): oversizedImageSkipped"]?.level, .info)
        XCTAssertEqual(byMessage["Resolved notice: watchedFolderAccessLost"]?.level, .info)
        let stop = byMessage["Stopped watching Desktop"]
        XCTAssertEqual(stop?.level, .info)
        XCTAssertEqual(stop?.action, .stopWatchingFolder, "an .action transition records its token")
        XCTAssertEqual(recent.count, events.count, "each transition is a distinct row")
    }

    // Test 14: a folder-loss .posted is .warning and names the folder.
    func testFolderLossPostedIsWarningWithFolderName() async {
        let log = makeLog()
        await log.append(NoticeLogEvent(notice: folder, transition: .posted))
        let row = await log.recent().first
        XCTAssertEqual(row?.level, .warning)
        XCTAssertEqual(row?.message, "Watched folder Desktop access lost")
        XCTAssertEqual(row?.kind, .watchedFolderAccessLost)
    }

    // A capture-failure .posted is .error.
    func testCaptureFailurePostedIsError() async {
        let log = makeLog()
        await log.append(NoticeLogEvent(notice: .captureFailed(reason: .storeWrite), transition: .posted))
        let row = await log.recent().first
        XCTAssertEqual(row?.level, .error)
        XCTAssertEqual(row?.message, "Capture failed: storeWrite")
    }

    // L3 (ui-15): each new permission notice posts a fixed metadata string at .warning.
    func testPostedMessageAndLevelForNewKinds() async {
        let log = makeLog()
        await log.append(NoticeLogEvent(notice: .clipboardAccessNeeded(), transition: .posted))
        await log.append(NoticeLogEvent(notice: .screenRecordingNeeded(), transition: .posted))
        let recent = await log.recent()

        let clipboard = recent.first { $0.kind == .clipboardAccessNeeded }
        XCTAssertEqual(clipboard?.level, .warning)
        XCTAssertEqual(clipboard?.message, "Clipboard access needed")

        let recording = recent.first { $0.kind == .screenRecordingNeeded }
        XCTAssertEqual(recording?.level, .warning)
        XCTAssertEqual(recording?.message, "Screen recording access needed")
    }

    // fix-19: a posted oversizedText notice logs at .info (a routine advisory, like the image skip)
    // with a metadata-only line naming the cap + source app, never the copy's real size or content.
    func testOversizedTextPostedIsInfoWithCapAndSource() async {
        let log = makeLog()
        let notice = UserNotice.oversizedText(limitBytes: 64, sourceApp: "Safari")
        await log.append(NoticeLogEvent(notice: notice, transition: .posted))
        let row = await log.recent().first

        XCTAssertEqual(row?.level, .info, "an oversized-text advisory is .info, matching the image skip")
        XCTAssertEqual(row?.message, "Copy skipped: over \(LogMessage.formatBytes(64)) cap from Safari")
        XCTAssertEqual(row?.kind, .oversizedTextSkipped)
    }

    // L4 (ui-15): the three new actions map to fixed, metadata-only action lines.
    func testActionMessagesForNewActions() async {
        let log = makeLog()
        let clipboard = UserNotice.clipboardAccessNeeded()
        let recording = UserNotice.screenRecordingNeeded()
        await log.append(NoticeLogEvent(notice: clipboard, transition: .action(.reviewPermissions)))
        await log.append(NoticeLogEvent(notice: clipboard, transition: .action(.grantClipboardAccess)))
        await log.append(NoticeLogEvent(notice: recording, transition: .action(.openScreenRecordingSettings)))
        let recent = await log.recent()

        XCTAssertEqual(recent.first { $0.action == .reviewPermissions }?.message, "Opened the Permissions settings")
        XCTAssertEqual(recent.first { $0.action == .grantClipboardAccess }?.message, "Requested clipboard access")
        XCTAssertEqual(recent.first { $0.action == .openScreenRecordingSettings }?.message, "Opened Screen Recording settings")
    }

    // MARK: notice id threading (ui-19 reads LogEntry.noticeID)

    // The notice's stable id rides the log row and round-trips through the store.
    func testNoticeEventStoresNoticeID() async {
        let log = makeLog()
        let event = NoticeLogEvent(notice: folder, transition: .posted)
        await log.append(event)
        let row = await log.recent().first
        XCTAssertEqual(row?.noticeID, event.notice.id, "the notice's id round-trips onto the log row")
    }

    // Two folder-loss notices for DIFFERENT folders thread apart by noticeID, while repeated
    // transitions of ONE folder notice share one noticeID (so ui-19 can group them).
    func testTwoFolderNoticesThreadByDistinctNoticeID() async {
        let log = makeLog()
        let folderA = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Desktop")
        let folderB = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Downloads")
        await log.append(NoticeLogEvent(notice: folderA, transition: .posted))
        await log.append(NoticeLogEvent(notice: folderA, transition: .reTriggered))
        await log.append(NoticeLogEvent(notice: folderB, transition: .posted))
        let recent = await log.recent()

        XCTAssertNotEqual(folderA.id, folderB.id, "different folders carry different notice ids")
        XCTAssertEqual(recent.filter { $0.noticeID == folderA.id }.count, 2,
                       "both transitions of one folder share one noticeID")
        XCTAssertEqual(recent.filter { $0.noticeID == folderB.id }.count, 1,
                       "the other folder is a distinct thread")
        XCTAssertEqual(Set(recent.compactMap(\.noticeID)), [folderA.id, folderB.id])
    }

    // The stored noticeID is metadata only: the bare kind raw value, or kind+folder-UUID for folder
    // loss. It is derived from kind/detail, so it can never carry clipboard content.
    func testNoticeIDIsMetadataNeverContent() async {
        let log = makeLog()
        await log.append(NoticeLogEvent(notice: folder, transition: .posted))
        await log.append(NoticeLogEvent(notice: oversize, transition: .posted))
        let recent = await log.recent()

        let folderRow = recent.first { $0.kind == .watchedFolderAccessLost }
        XCTAssertEqual(folderRow?.noticeID, folder.id)
        XCTAssertEqual(folderRow?.noticeID?.hasPrefix("watchedFolderAccessLost:"), true,
                       "folder-loss id is kind + folder UUID, never content")

        let oversizeRow = recent.first { $0.kind == .oversizedImageSkipped }
        XCTAssertEqual(oversizeRow?.noticeID, "oversizedImageSkipped",
                       "a singleton-kind id is just the kind raw value")
    }
}
