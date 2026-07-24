// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

@MainActor
final class NoticeCenterTests: XCTestCase {
    /// Reference-typed settings backing so the center's getter/mutate closures share one store,
    /// the same shape as the AppDelegate's SettingsStore wiring.
    private final class SettingsBox { var settings: AppSettings = .default }

    /// Captures the metadata-only events the onLog seam fires, in dispatch order. feature-16 swaps
    /// in the real log store; here a spy proves one event per transition and that the payload is
    /// metadata only.
    @MainActor
    private final class LogSpy {
        private(set) var events: [NoticeLogEvent] = []
        var transitions: [NoticeTransition] { events.map(\.transition) }
        func record(_ event: NoticeLogEvent) { events.append(event) }
    }

    private func makeCenter() -> (NoticeCenter, SettingsBox) {
        let box = SettingsBox()
        let center = NoticeCenter(
            settings: { box.settings },
            mutate: { transform in transform(&box.settings) }
        )
        return (center, box)
    }

    private func isListed(_ center: NoticeCenter, _ notice: UserNotice) -> Bool {
        center.listed.contains { $0.id == notice.id }
    }
    private func isInInbox(_ center: NoticeCenter, _ notice: UserNotice) -> Bool {
        center.inbox.contains { $0.id == notice.id }
    }
    private func state(_ center: NoticeCenter, _ notice: UserNotice) -> NoticeLifecycleState? {
        center.entries.first { $0.id == notice.id }?.state
    }

    // MARK: - Security (release blockers)

    // Test 1: only a suppressible (advisory) kind may enter suppressedNotices. A permission kind
    // can NEVER be muted; silencing it would quietly disable a feature the user turned on.
    func testSuppressWritesOnlyForSuppressibleKinds() {
        let (center, box) = makeCenter()
        center.suppress(.oversizedImageSkipped)
        XCTAssertEqual(box.settings.suppressedNotices, [NoticeKind.oversizedImageSkipped.rawValue])

        center.suppress(.watchedFolderAccessLost)
        center.suppress(.clipboardCaptureFailed)
        XCTAssertEqual(box.settings.suppressedNotices, [NoticeKind.oversizedImageSkipped.rawValue],
                       "a permission kind must never enter suppressedNotices")
    }

    // Test 2: snooze and dismiss are per-occurrence dismissal, not a mute. Neither may ever write
    // suppressedNotices, for an advisory or a permission notice.
    func testSnoozeAndDismissNeverWriteSuppressedNotices() {
        let (center, box) = makeCenter()
        let advisory = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        let permission = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")
        center.post(advisory)
        center.post(permission)

        center.snooze(advisory)
        center.snooze(permission)
        center.dismiss(advisory)
        center.dismiss(permission)

        XCTAssertTrue(box.settings.suppressedNotices.isEmpty,
                      "snooze/dismiss must never mute a kind")
    }

    // Test 3: resolving a notice clears it but is never a mute.
    func testResolveNeverWritesSuppressedNotices() {
        let (center, box) = makeCenter()
        let permission = UserNotice.captureFailed(reason: .storeWrite)
        center.post(permission)
        center.resolve(permission)
        XCTAssertTrue(box.settings.suppressedNotices.isEmpty, "resolve must never mute a kind")
    }

    // Test 4: the onLog event carries metadata only. UserNotice has no content field by
    // construction; the event inherits that. The strings exposed are the metadata title/message.
    func testNoticeLogEventCarriesMetadataOnly() {
        let (center, _) = makeCenter()
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        let folder = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        center.post(folder)
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024, sourceApp: "Shottr"))

        XCTAssertEqual(spy.events.count, 2)
        // The only strings on the event are the kind's metadata title/message; there is no content
        // field to leak (a compile-time guarantee: UserNotice has none).
        XCTAssertEqual(spy.events[0].notice.title, "Folder access needed")
        XCTAssertTrue(spy.events[1].notice.message.contains("Shottr"),
                      "metadata (the source display name) may appear; clipboard content never can")
    }

    // K1 (SECURITY, release blocker): the suppress guard rejects the two ui-15 permission kinds. A
    // muted clipboard/recording notice would silently disable a capability the user relies on, so
    // suppress must write nothing.
    func testSuppressRejectsNewPermissionKinds() {
        let (center, box) = makeCenter()
        center.suppress(.clipboardAccessNeeded)
        center.suppress(.screenRecordingNeeded)
        XCTAssertTrue(box.settings.suppressedNotices.isEmpty,
                      "a ui-15 permission kind must never enter suppressedNotices")
    }

    // K2: posting then resolving the clipboard permission notice clears it from every slice and
    // emits exactly one .resolved event.
    func testPostThenResolveClipboardAccessNeededClears() {
        let (center, _) = makeCenter()
        let spy = LogSpy()
        let notice = UserNotice.clipboardAccessNeeded()
        center.post(notice)
        XCTAssertEqual(center.badgeSeverity, .permission)
        center.onLog = { spy.record($0) }   // attach after post so we measure only the resolve

        center.resolvePermission(id: NoticeKind.clipboardAccessNeeded.rawValue)
        XCTAssertFalse(isListed(center, notice))
        XCTAssertFalse(isInInbox(center, notice))
        XCTAssertEqual(spy.transitions, [.resolved], "one .resolved event on grant")
    }

    // K3: the screen-recording sibling of K2.
    func testPostThenResolveScreenRecordingNeededClears() {
        let (center, _) = makeCenter()
        let spy = LogSpy()
        let notice = UserNotice.screenRecordingNeeded()
        center.post(notice)
        XCTAssertEqual(center.badgeSeverity, .permission)
        center.onLog = { spy.record($0) }

        center.resolvePermission(id: NoticeKind.screenRecordingNeeded.rawValue)
        XCTAssertFalse(isListed(center, notice))
        XCTAssertFalse(isInInbox(center, notice))
        XCTAssertEqual(spy.transitions, [.resolved])
    }

    // MARK: - Lifecycle + slices

    // Test 11: "Later" clears the icon badge but keeps the notice listed (menu + history) and in
    // the inbox.
    func testSnoozeClearsBadgeButStaysListed() {
        let (center, _) = makeCenter()
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")
        center.post(notice)
        XCTAssertEqual(center.badgeSeverity, .permission)
        XCTAssertTrue(isListed(center, notice))

        center.snooze(notice)
        XCTAssertNil(center.badgeSeverity, "Later drops the icon badge")
        XCTAssertTrue(isListed(center, notice), "but the notice stays listed")
        XCTAssertTrue(isInInbox(center, notice))
        XCTAssertEqual(state(center, notice), .snoozed)
    }

    // Test 12: the ✕ close removes the notice from the listed slice (and the badge) but keeps it in
    // the popover inbox this session.
    func testDismissRemovesFromListedButStaysInInbox() {
        let (center, _) = makeCenter()
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")
        center.post(notice)

        center.dismiss(notice)
        XCTAssertFalse(isListed(center, notice), "✕ removes from the menu + history")
        XCTAssertNil(center.badgeSeverity)
        XCTAssertTrue(isInInbox(center, notice), "but it stays in the inbox this session")
        XCTAssertEqual(state(center, notice), .closed)
    }

    // Test 13: a re-post of the same id re-arms a snoozed entry back to active (badge returns).
    func testRePostReArmsSnoozedToActive() {
        let (center, _) = makeCenter()
        let folderID = UUID()
        let notice = UserNotice.watchedFolderAccessLost(folderID: folderID, folderDisplayName: "A")
        center.post(notice)
        center.snooze(notice)
        XCTAssertNil(center.badgeSeverity)

        center.post(.watchedFolderAccessLost(folderID: folderID, folderDisplayName: "A"))
        XCTAssertEqual(center.badgeSeverity, .permission, "a re-trigger restores the badge")
        XCTAssertEqual(state(center, notice), .active)
        XCTAssertTrue(isListed(center, notice))
    }

    // Test 14: a re-post re-arms a closed entry back to active (it re-joins the listed slice).
    func testRePostReArmsClosedToActive() {
        let (center, _) = makeCenter()
        let folderID = UUID()
        let notice = UserNotice.watchedFolderAccessLost(folderID: folderID, folderDisplayName: "A")
        center.post(notice)
        center.dismiss(notice)
        XCTAssertFalse(isListed(center, notice))

        center.post(.watchedFolderAccessLost(folderID: folderID, folderDisplayName: "A"))
        XCTAssertTrue(isListed(center, notice), "a closed notice re-joins listed on re-trigger")
        XCTAssertEqual(center.badgeSeverity, .permission)
        XCTAssertEqual(state(center, notice), .active)
    }

    // Test 15: resolving removes the entry from EVERY slice (it survives only in the log).
    func testResolveRemovesFromEverySlice() {
        let (center, _) = makeCenter()
        let notice = UserNotice.captureFailed(reason: .unreadable)
        center.post(notice)
        center.resolve(notice)
        XCTAssertFalse(isListed(center, notice))
        XCTAssertFalse(isInInbox(center, notice))
        XCTAssertNil(center.badgeSeverity)
        XCTAssertTrue(center.entries.isEmpty)
    }

    // Test 16: the advisory coalesce count survives a snooze + re-arm.
    func testAdvisoryCoalesceCountSurvivesReArm() {
        let (center, _) = makeCenter()
        let notice = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        XCTAssertEqual(center.entries.first?.notice.count, 2)

        center.snooze(notice)
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        XCTAssertEqual(center.entries.first?.notice.count, 3, "count keeps coalescing across a re-arm")
        XCTAssertEqual(state(center, notice), .active)
    }

    // Test 17: per-folder dedupe under the entries model. Two folders -> two entries; the same
    // folder twice -> one; resolving one leaves the other.
    func testPerFolderDedupeUnderEntries() {
        let (center, _) = makeCenter()
        let folderA = UUID()
        center.post(.watchedFolderAccessLost(folderID: folderA, folderDisplayName: "Shots"))
        center.post(.watchedFolderAccessLost(folderID: folderA, folderDisplayName: "Shots"))
        XCTAssertEqual(center.entries.count, 1, "same-folder repeats are one entry")

        let folderB = UUID()
        center.post(.watchedFolderAccessLost(folderID: folderB, folderDisplayName: "B"))
        XCTAssertEqual(center.entries.count, 2, "different folders are distinct entries")
        center.resolvePermission(id: UserNotice.watchedFolderAccessLostID(folderID: folderA))
        XCTAssertEqual(center.entries.count, 1, "resolving one leaves the other")
        XCTAssertEqual(center.entries.first?.id, UserNotice.watchedFolderAccessLostID(folderID: folderB))
    }

    // Test 18 (ui-18): noteOpened fires exactly one .opened and changes NOTHING. A click that
    // opens the popover must not dismiss, snooze, or resolve the notice: the badge stays lit, the
    // entry stays Active, and it stays listed + in the inbox. Opening is a log event, not a
    // lifecycle move.
    func testNoteOpenedEmitsOpenedWithoutStateChange() {
        let (center, _) = makeCenter()
        let spy = LogSpy()
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")
        center.post(notice)
        center.onLog = { spy.record($0) }   // attach AFTER post so we measure only the open

        let before = center.entries
        center.noteOpened(notice)

        XCTAssertEqual(spy.transitions, [.opened], "noteOpened emits exactly one .opened event")
        XCTAssertEqual(center.entries, before, "opening changes no entry/state")
        XCTAssertEqual(state(center, notice), .active, "the notice stays Active after opening")
        XCTAssertEqual(center.badgeSeverity, .permission, "the badge stays lit (opening != dismiss)")
        XCTAssertTrue(isListed(center, notice), "the notice stays listed")
        XCTAssertTrue(isInInbox(center, notice))
    }

    // Test 19 (ui-18): opening a SNOOZED notice keeps it snoozed and the badge dark. Opening never
    // re-arms (only a re-post does), so viewing a snoozed notice from the inbox doesn't re-light it.
    func testNoteOpenedOnSnoozedKeepsSnoozed() {
        let (center, _) = makeCenter()
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")
        center.post(notice)
        center.snooze(notice)
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        center.noteOpened(notice)

        XCTAssertEqual(spy.transitions, [.opened], "one .opened, nothing else")
        XCTAssertEqual(state(center, notice), .snoozed, "opening does not re-arm a snoozed notice")
        XCTAssertNil(center.badgeSeverity, "a snoozed notice's badge stays dark when opened")
    }

    // MARK: - The onLog seam

    // Test 22: one event per transition, in dispatch order.
    func testOnLogEmitsOnePerTransitionInOrder() {
        let (center, _) = makeCenter()
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        let folderID = UUID()
        func notice() -> UserNotice {
            .watchedFolderAccessLost(folderID: folderID, folderDisplayName: "A")
        }
        center.post(notice())        // .posted
        center.snooze(notice())      // .snoozed
        center.post(notice())        // .reTriggered (was snoozed)
        center.dismiss(notice())     // .closed
        center.post(notice())        // .reTriggered (was closed)
        center.resolve(notice())     // .resolved

        XCTAssertEqual(spy.transitions,
                       [.posted, .snoozed, .reTriggered, .closed, .reTriggered, .resolved])
    }

    // Test 23: suppress emits one .suppressed per removed entry, removes it, and writes the mute.
    func testSuppressEmitsSuppressedOncePerRemovedEntry() {
        let (center, box) = makeCenter()
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.suppress(.oversizedImageSkipped)

        XCTAssertEqual(spy.transitions, [.posted, .suppressed])
        XCTAssertTrue(center.entries.isEmpty, "the suppressed entry is removed")
        XCTAssertTrue(box.settings.suppressedNotices.contains(NoticeKind.oversizedImageSkipped.rawValue))
    }

    // Test 24: a rejected suppress (permission kind) emits nothing and leaves the set unchanged.
    func testRejectedSuppressEmitsNothing() {
        let (center, box) = makeCenter()
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        center.suppress(.watchedFolderAccessLost)
        XCTAssertTrue(spy.events.isEmpty, "a rejected suppress logs nothing")
        XCTAssertTrue(box.settings.suppressedNotices.isEmpty, "and writes nothing")
    }

    // Test 25: a cross-cutting action emits an .action event per removed entry and flips the
    // setting.
    func testCrossCuttingActionsEmitActionEvents() {
        let (center, box) = makeCenter()
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.captureFailed(reason: .storeWrite))
        center.disableClipboardImageCapture()

        let actionEvents = spy.transitions.filter { $0 == .action(.disableCapture) }
        XCTAssertEqual(actionEvents.count, 2, "one .action per removed entry")
        XCTAssertTrue(center.entries.isEmpty)
        XCTAssertFalse(box.settings.captureClipboardImages)
    }

    // Test 25b: the folder-watch sibling of test 25. disableFolderWatching emits one
    // .action(.disableFolderWatching) per removed folder notice and flips the setting off.
    func testDisableFolderWatchingEmitsActionEvents() {
        let (center, box) = makeCenter()
        box.settings.screenshotAutoCaptureEnabled = true
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A"))
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "B"))
        center.disableFolderWatching()

        let actionEvents = spy.transitions.filter { $0 == .action(.disableFolderWatching) }
        XCTAssertEqual(actionEvents.count, 2, "one .action per removed folder notice")
        XCTAssertTrue(center.entries.isEmpty)
        XCTAssertFalse(box.settings.screenshotAutoCaptureEnabled)
    }

    // Test 27: noteAction is the log-only path the app uses for grantFolderAccess/stopWatchingFolder/
    // raiseLimit. It emits exactly one .action and leaves the entry's state and membership untouched.
    func testNoteActionEmitsActionWithoutChangingEntry() {
        let (center, _) = makeCenter()
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")
        center.post(notice)

        center.noteAction(.grantFolderAccess, on: notice)

        XCTAssertEqual(spy.transitions, [.posted, .action(.grantFolderAccess)],
                       "noteAction logs exactly one .action and nothing else")
        XCTAssertEqual(state(center, notice), .active, "the entry's state is untouched")
        XCTAssertTrue(isListed(center, notice), "and the entry stays in the live store")
        XCTAssertEqual(center.entries.count, 1)
    }

    // Test 28: snooze/dismiss/resolve of an id that was never posted is a no-op: no crash, the live
    // store is unchanged, and nothing is logged.
    func testTransitionOfUnknownIdIsNoOp() {
        let (center, _) = makeCenter()
        let existing = UserNotice.captureFailed(reason: .storeWrite)
        center.post(existing)
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        let ghost = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Ghost")
        center.snooze(ghost)
        center.dismiss(ghost)
        center.resolve(ghost)

        XCTAssertEqual(center.entries.count, 1, "no entry created or removed for an unknown id")
        XCTAssertEqual(state(center, existing), .active, "the existing entry is untouched")
        XCTAssertTrue(spy.events.isEmpty, "a transition on an unknown id logs nothing")
    }

    // Test 29: posting the same id twice while it is still Active logs .posted both times.
    // .reTriggered is reserved for re-arming a snoozed/closed entry, not a still-active repeat.
    func testRepeatPostWhileActiveLogsPostedNotReTriggered() {
        let (center, _) = makeCenter()
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))

        XCTAssertEqual(spy.transitions, [.posted, .posted],
                       ".reTriggered is only for re-arming a snoozed/closed entry")
        XCTAssertEqual(center.entries.count, 1)
        XCTAssertEqual(center.entries.first?.notice.count, 2, "the advisory still coalesces its count")
    }

    // Test 30: primaryListedNotice / badgeNotice(forListed:) applies permission-first precedence over
    // the LISTED slice, which includes snoozed entries (unlike the active-only badge).
    func testPrimaryListedNoticePrecedenceOverMixedListedSlice() {
        let (center, _) = makeCenter()
        let advisory = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        let permission = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A")
        center.post(advisory)
        center.post(permission)
        center.snooze(advisory)   // a snoozed advisory still sits in the Listed slice

        XCTAssertTrue(isListed(center, advisory), "the snoozed advisory is part of the Listed slice")
        XCTAssertEqual(center.primaryListedNotice?.id, permission.id,
                       "permission-first precedence wins over a mixed Listed slice")

        // Snooze the permission too: the active-only badge goes dark, but the Listed precedence
        // winner still reads the snoozed entries and returns the permission notice.
        center.snooze(permission)
        XCTAssertNil(center.badgeSeverity, "no active notice -> no badge")
        XCTAssertEqual(center.primaryListedNotice?.id, permission.id,
                       "primaryListedNotice reads the Listed slice, which includes snoozed entries")
        XCTAssertEqual(NoticeDecision.badgeNotice(forListed: center.entries)?.id, permission.id)
    }

    // Test 26: a post of an already-muted advisory creates no entry and fires nothing.
    func testSuppressedAdvisoryPostEmitsNothing() {
        let (center, box) = makeCenter()
        box.settings.suppressedNotices = [NoticeKind.oversizedImageSkipped.rawValue]
        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        XCTAssertTrue(center.entries.isEmpty, "a muted advisory never becomes an entry")
        XCTAssertNil(center.badgeSeverity)
        XCTAssertTrue(spy.events.isEmpty, "nothing fired, so nothing is logged")
    }

    // MARK: - Migrated ui-12 cases

    func testTwoOversizedSkipsCoalesceWithCount() {
        let (center, _) = makeCenter()
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        XCTAssertEqual(center.entries.first?.notice.count, 2, "repeats collapse into one notice that counts")
        XCTAssertEqual(center.entries.first?.notice.title, "2 items not captured")
        XCTAssertEqual(center.badgeSeverity, .advisory)
    }

    func testResolveClearsPermission() {
        let (center, _) = makeCenter()
        let notice = UserNotice.captureFailed(reason: .storeWrite)
        center.post(notice)
        XCTAssertEqual(center.badgeSeverity, .permission)
        center.resolve(notice)
        XCTAssertTrue(center.entries.isEmpty)
        XCTAssertNil(center.badgeSeverity)
    }

    func testSuppressRemovesLiveAdvisoryAndMutes() {
        let (center, box) = makeCenter()
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.suppress(.oversizedImageSkipped)
        XCTAssertTrue(center.entries.isEmpty)
        XCTAssertTrue(box.settings.suppressedNotices.contains(NoticeKind.oversizedImageSkipped.rawValue))
    }

    // fix-19: the new advisory kind flows through the suppress mechanism exactly like the image one:
    // suppress writes its raw value into suppressedNotices and removes the live entry, and a later
    // post of the muted kind never becomes an entry. The permission-kind guard is unchanged (it is
    // pinned generally by testSuppressWritesOnlyForSuppressibleKinds); this is the new-kind arm.
    func testOversizedTextSuppressionWritesRemovesAndThenDrops() {
        let (center, box) = makeCenter()
        center.post(.oversizedText(limitBytes: 64))
        XCTAssertFalse(center.entries.isEmpty, "an unmuted oversizedText advisory becomes an entry")

        center.suppress(.oversizedTextSkipped)
        XCTAssertTrue(center.entries.isEmpty, "suppress removes the live entry")
        XCTAssertTrue(box.settings.suppressedNotices.contains(NoticeKind.oversizedTextSkipped.rawValue),
                      "the advisory kind's raw value is written into the muted set")

        let spy = LogSpy()
        center.onLog = { spy.record($0) }
        center.post(.oversizedText(limitBytes: 64))
        XCTAssertTrue(center.entries.isEmpty, "a muted oversizedText never becomes an entry again")
        XCTAssertNil(center.badgeSeverity)
        XCTAssertTrue(spy.events.isEmpty, "nothing fired, so nothing is logged")
    }

    func testDisableClipboardImageCaptureFlipsSettingAndClearsNotices() {
        let (center, box) = makeCenter()
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.captureFailed(reason: .storeWrite))
        center.disableClipboardImageCapture()
        XCTAssertFalse(box.settings.captureClipboardImages, "capture is turned off")
        XCTAssertTrue(center.entries.isEmpty, "the oversize + capture-failure notices are cleared")
    }

    func testDisableFolderWatchingFlipsSettingAndClearsFolderNotices() {
        let (center, box) = makeCenter()
        box.settings.screenshotAutoCaptureEnabled = true
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A"))
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "B"))
        center.disableFolderWatching()
        XCTAssertFalse(box.settings.screenshotAutoCaptureEnabled, "folder watching is turned off")
        XCTAssertTrue(center.entries.isEmpty, "every folder-access notice is cleared")
        XCTAssertNil(center.badgeSeverity)
    }

    // MARK: - fix-06: a terminal disable resolves the notice so the Logs pill leaves Active

    // A disable IS a resolution (the user turned the feature off), so the trail must read like the
    // stop/grant paths: the `.action` audit record of the click, then a `.resolved` per removed
    // entry. Before fix-06 the disable emitted only `.action`, so the Logs thread stayed pilled
    // "Active" forever even though the live notice was gone (Issues-fix item 4a).

    // Item 1: disableFolderWatching emits `.resolved` for the removed folder entry AND drops it.
    func testDisableFolderWatchingEmitsResolvedAndRemovesEntry() {
        let (center, box) = makeCenter()
        box.settings.screenshotAutoCaptureEnabled = true
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        center.post(notice)
        let spy = LogSpy()
        center.onLog = { spy.record($0) }   // attach AFTER post so we measure only the disable

        center.disableFolderWatching()

        XCTAssertTrue(spy.transitions.contains(.resolved),
                      "a disable resolves the notice it removes (the Logs pill reads this)")
        XCTAssertEqual(spy.transitions, [.action(.disableFolderWatching), .resolved],
                       "the click is logged first, the resolution last (so .resolved is the newest row)")
        XCTAssertFalse(center.entries.contains { $0.id == notice.id }, "the live entry is removed")
        XCTAssertFalse(box.settings.screenshotAutoCaptureEnabled)
    }

    // Item 2: disableClipboardImageCapture emits `.action` then `.resolved` per removed entry, for
    // each of the clipboard-image notice kinds it clears.
    func testDisableClipboardImageCaptureEmitsResolvedAndRemovesEntries() {
        let (center, box) = makeCenter()
        let oversize = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        let failure = UserNotice.captureFailed(reason: .storeWrite)
        center.post(oversize)
        center.post(failure)
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        center.disableClipboardImageCapture()

        XCTAssertEqual(spy.transitions.filter { $0 == .resolved }.count, 2,
                       "one .resolved per removed clipboard-image entry")
        XCTAssertEqual(spy.transitions.filter { $0 == .action(.disableCapture) }.count, 2,
                       "the .action audit record is still emitted per removed entry")
        // Within each notice id's rows the .action precedes the .resolved, so the resolved row is
        // newest for that thread and the pill flips off Active.
        for id in [oversize.id, failure.id] {
            let forID = spy.events.enumerated().filter { $0.element.notice.id == id }
            let actionIdx = forID.first { $0.element.transition == .action(.disableCapture) }?.offset
            let resolvedIdx = forID.first { $0.element.transition == .resolved }?.offset
            XCTAssertNotNil(actionIdx)
            XCTAssertNotNil(resolvedIdx)
            XCTAssertLessThan(actionIdx ?? 0, resolvedIdx ?? 0, "\(id): .resolved follows its .action")
        }
        XCTAssertTrue(center.entries.isEmpty, "both clipboard-image notices are removed")
        XCTAssertFalse(box.settings.captureClipboardImages)
    }

    // Item 3 (SECURITY, release blocker): a disable RESOLVES, it never MUTES. The path emits
    // `.resolved`, never `.suppressed`, and writes nothing to suppressedNotices — so a permission/
    // action-needed kind (watchedFolderAccessLost, clipboardCaptureFailed) can never be silenced by
    // this route (CLAUDE.md §6 invariant).
    func testDisableResolvesButNeverMutes() {
        let (center, box) = makeCenter()
        box.settings.screenshotAutoCaptureEnabled = true
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A"))
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.captureFailed(reason: .unreadable))
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        center.disableFolderWatching()
        center.disableClipboardImageCapture()

        XCTAssertTrue(box.settings.suppressedNotices.isEmpty,
                      "a disable resolves the condition, it must never mute a kind")
        XCTAssertTrue(spy.transitions.contains(.resolved), "the disable path emits .resolved")
        XCTAssertFalse(spy.transitions.contains(.suppressed), "and never .suppressed")
    }

    // Item 4: the emitted-transitions proof that the Logs pill leaves Active. LogsViewModel.pill(for:)
    // reads the NEWEST row of a thread; emitting `.resolved` last makes it the newest, so the pill
    // returns .resolved instead of falling through to .active on a stray .action (a pure Core check on
    // the emit order, cleaner than reaching into CopyNestUI; the UI pill->.resolved mapping itself is
    // already pinned by LogsViewModelTests.testPillIsNewestTransition).
    func testDisableEmitsResolvedAsNewestTransitionForLogsPill() {
        let (center, box) = makeCenter()
        box.settings.screenshotAutoCaptureEnabled = true
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        center.post(notice)
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        center.disableFolderWatching()

        XCTAssertEqual(spy.transitions.last, .resolved,
                       "the newest emitted transition is .resolved, so the Logs pill reads Resolved not Active")
    }

    // Item 5 (metadata only): the events this path emits carry UserNotice metadata (kind, folder
    // display name) and never clipboard content. UserNotice has no content field by construction; the
    // resolved/action events inherit that.
    func testDisableResolveEventsCarryMetadataOnly() {
        let (center, box) = makeCenter()
        box.settings.screenshotAutoCaptureEnabled = true
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        center.post(notice)
        let spy = LogSpy()
        center.onLog = { spy.record($0) }

        center.disableFolderWatching()

        guard let resolved = spy.events.first(where: { $0.transition == .resolved }) else {
            return XCTFail("expected a .resolved event")
        }
        XCTAssertEqual(resolved.notice.kind, .watchedFolderAccessLost)
        XCTAssertEqual(resolved.notice.title, "Folder access needed",
                       "the only strings are the kind's metadata title/message; there is no content field to leak")
        XCTAssertEqual(resolved.notice.id, notice.id, "the event carries the notice's metadata id, not content")
    }
}
