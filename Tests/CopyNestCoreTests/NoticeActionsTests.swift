// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-15: each `UserNotice` declares its action buttons as data (`UserNotice.actions`), so a
/// surface renders any kind by looping with no per-kind UI switch. These tests pin the per-kind
/// tables, the universal `.later`, and the metadata-only titles, all on the Core model with NO
/// view: a future kind that forgets its `actions` entry fails here, not in a view.
final class NoticeActionsTests: XCTestCase {

    private func ids(_ notice: UserNotice) -> [NoticeAction] { notice.actions.map(\.id) }
    private func roles(_ notice: UserNotice) -> [NoticeActionRole] { notice.actions.map(\.role) }

    // MARK: Security (release blocker) — written first

    // Test 5: an action title can only ever interpolate folder metadata (the display name), never
    // clipboard content. "Stop watching FOLDER" is the one title that varies, and it varies only by
    // the folder display name passed in.
    func testActionDescriptorTitlesAreMetadataOnly() {
        let folderName = "Screenshots"
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: folderName)
        let stop = notice.actions.first { $0.id == .stopWatchingFolder }
        XCTAssertEqual(stop?.title, "Stop watching \(folderName)",
                       "the only interpolated title carries the folder display name, never content")

        // Every other title across every kind is a fixed string (no interpolation surface at all).
        let fixedTitles = Set([
            "Raise limit", "Disable capture", "Don't show again", "Later",
            "Grant Access…", "Turn off folder watching",
        ])
        let oversize = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024, sourceApp: "Shottr")
        let unreadable = UserNotice.captureFailed(reason: .unreadable)
        let storeWrite = UserNotice.captureFailed(reason: .storeWrite)
        for notice in [oversize, unreadable, storeWrite] {
            for descriptor in notice.actions {
                XCTAssertTrue(fixedTitles.contains(descriptor.title),
                              "\(descriptor.title) must be a fixed metadata-only title")
            }
        }
    }

    // Test 5b (ui-18 security pin, release blocker): a PERMISSION kind's action data never carries
    // `.suppressAdvisory`. ui-18 renders actions by looping over this list, so "no Don't-show-again
    // button on a permission notice" falls out of the data with no UI `if`. A permission kind can
    // never be muted (the Core `suppress` guard is the second layer); this pins the first. Green on
    // first run by design: feature-15 already shaped the data this way, and this guards it forever.
    func testPermissionKindRendersNoSuppressButton() {
        for kind in NoticeKind.allCases where kind.severity == .permission {
            let notice = Self.representativeNotice(for: kind)
            XCTAssertFalse(ids(notice).contains(.suppressAdvisory),
                           "\(kind.rawValue) is a permission kind and must offer no suppress affordance")
        }
        // The advisory kind is the only one that may carry it (the positive control).
        let advisory = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        XCTAssertTrue(ids(advisory).contains(.suppressAdvisory),
                      "the advisory kind keeps its Don't-show-again affordance")
    }

    // MARK: Per-kind action tables

    // Test 6: the oversize advisory's four buttons, in order, with ids + roles + titles.
    func testOversizedActionsAreData() {
        let notice = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024)
        XCTAssertEqual(notice.actions, [
            .init(id: .raiseLimit, title: "Raise limit", role: .primary),
            .init(id: .disableCapture, title: "Disable capture", role: .standard),
            .init(id: .suppressAdvisory, title: "Don't show again", role: .destructive),
            .init(id: .later, title: "Later", role: .cancel),
        ])
    }

    // fix-19: the oversized-text advisory's buttons. It shares Raise limit + Don't-show-again + Later
    // with the image advisory, but has NO "Disable capture" -- there is no text-capture toggle to turn
    // off (unlike clipboard images), so raising the cap or muting are the only moves.
    func testOversizedTextActionsAreData() {
        let notice = UserNotice.oversizedText(limitBytes: 64)
        XCTAssertEqual(notice.actions, [
            .init(id: .raiseLimit, title: "Raise limit", role: .primary),
            .init(id: .suppressAdvisory, title: "Don't show again", role: .destructive),
            .init(id: .later, title: "Later", role: .cancel),
        ])
        XCTAssertFalse(ids(notice).contains(.disableCapture),
                       "there is no text-capture toggle, so no Disable-capture affordance")
    }

    // Test 7: an unreadable-image failure offers Disable capture (the only remedy) + Later.
    func testUnreadableFailureActionsAreData() {
        let notice = UserNotice.captureFailed(reason: .unreadable)
        XCTAssertEqual(notice.actions, [
            .init(id: .disableCapture, title: "Disable capture", role: .primary),
            .init(id: .later, title: "Later", role: .cancel),
        ])
    }

    // Test 8: a store-write failure has no image-only remedy, so only the universal Later remains.
    func testStoreWriteFailureActionsAreLaterOnly() {
        let notice = UserNotice.captureFailed(reason: .storeWrite)
        XCTAssertEqual(notice.actions, [
            .init(id: .later, title: "Later", role: .cancel),
        ])
    }

    // Test 9: a folder loss offers Grant · Stop watching FOLDER · Turn off watching · Later.
    func testFolderLossActionsAreData() {
        let notice = UserNotice.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        XCTAssertEqual(notice.actions, [
            .init(id: .grantFolderAccess, title: "Grant Access…", role: .primary),
            .init(id: .stopWatchingFolder, title: "Stop watching Shots", role: .standard),
            .init(id: .disableFolderWatching, title: "Turn off folder watching", role: .destructive),
            .init(id: .later, title: "Later", role: .cancel),
        ])
    }

    // N1 (ui-15): the clipboard permission notice offers Grant access… (primary) · Review
    // permissions… (standard) · Later. No suppress affordance (it is a permission kind).
    func testClipboardAccessNeededActionsAreData() {
        let notice = UserNotice.clipboardAccessNeeded()
        XCTAssertEqual(notice.actions, [
            .init(id: .grantClipboardAccess, title: "Grant access…", role: .primary),
            .init(id: .reviewPermissions, title: "Review permissions…", role: .standard),
            .init(id: .later, title: "Later", role: .cancel),
        ])
    }

    // N2 (ui-15 / bug D): the screen-recording permission notice offers Grant access… (primary,
    // triggers the in-process grant then falls back to Settings) · Review permissions… (standard) ·
    // Later.
    func testScreenRecordingNeededActionsAreData() {
        let notice = UserNotice.screenRecordingNeeded()
        XCTAssertEqual(notice.actions, [
            .init(id: .openScreenRecordingSettings, title: "Grant access…", role: .primary),
            .init(id: .reviewPermissions, title: "Review permissions…", role: .standard),
            .init(id: .later, title: "Later", role: .cancel),
        ])
    }

    // Test 10: the "a new kind surfaces its actions with no UI-switch edit" proof. Every kind, built
    // as a representative notice, must produce a non-empty action list that ends with `.later`. A
    // future kind that forgets its `actions` entry fails HERE, on the Core model, not in a view.
    func testEveryKindEndsWithLaterAndIsNonEmpty() {
        for kind in NoticeKind.allCases {
            let notice = Self.representativeNotice(for: kind)
            XCTAssertFalse(notice.actions.isEmpty, "\(kind.rawValue) must declare at least one action")
            XCTAssertEqual(notice.actions.last?.id, .later, "\(kind.rawValue) must end with the universal Later")
        }
    }

    private static func representativeNotice(for kind: NoticeKind) -> UserNotice {
        switch kind {
        case .oversizedImageSkipped:
            return .oversizedImage(limitBytes: 10 * 1024 * 1024)
        case .clipboardCaptureFailed:
            return .captureFailed(reason: .unreadable)
        case .watchedFolderAccessLost:
            return .watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "Shots")
        case .clipboardAccessNeeded:
            return .clipboardAccessNeeded()
        case .screenRecordingNeeded:
            return .screenRecordingNeeded()
        case .settingsReset:
            return .settingsReset()
        case .oversizedTextSkipped:
            return .oversizedText(limitBytes: 64)
        case .decryptFailure:
            return .decryptFailure(count: 1)
        case .secureEnclaveFallback:
            return .secureEnclaveFallback()
        }
    }
}
