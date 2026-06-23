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

    private func makeCenter() -> (NoticeCenter, SettingsBox) {
        let box = SettingsBox()
        let center = NoticeCenter(
            settings: { box.settings },
            mutate: { transform in transform(&box.settings) }
        )
        return (center, box)
    }

    func testSuppressedAdvisoryIsNotPublished() {
        let (center, box) = makeCenter()
        box.settings.suppressedNotices = [NoticeKind.oversizedImageSkipped.rawValue]
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        XCTAssertNil(center.advisory, "a muted advisory is dropped")
        XCTAssertNil(center.badgeSeverity)
    }

    func testTwoOversizedSkipsCoalesceWithCount() {
        let (center, _) = makeCenter()
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        XCTAssertEqual(center.advisory?.count, 2, "repeats collapse into one notice that counts")
        XCTAssertEqual(center.advisory?.title, "2 items not captured")
        XCTAssertEqual(center.badgeSeverity, .advisory)
    }

    func testPermissionDedupesPerFolder() {
        let (center, _) = makeCenter()
        let folderA = UUID()
        center.post(.watchedFolderAccessLost(folderID: folderA, folderDisplayName: "Shots"))
        center.post(.watchedFolderAccessLost(folderID: folderA, folderDisplayName: "Shots"))
        // Same folder twice -> one notice: resolving it clears the permission slot entirely.
        center.resolvePermission(id: "watchedFolderAccessLost:\(folderA.uuidString)")
        XCTAssertNil(center.permission, "same-folder repeats are one notice")

        let folderB = UUID()
        center.post(.watchedFolderAccessLost(folderID: folderA, folderDisplayName: "A"))
        center.post(.watchedFolderAccessLost(folderID: folderB, folderDisplayName: "B"))
        center.resolvePermission(id: "watchedFolderAccessLost:\(folderA.uuidString)")
        XCTAssertNotNil(center.permission, "different folders are distinct notices; one remains")
    }

    func testSuppressWritesOnlyForSuppressibleKinds() {
        let (center, box) = makeCenter()
        center.suppress(.oversizedImageSkipped)
        XCTAssertEqual(box.settings.suppressedNotices, [NoticeKind.oversizedImageSkipped.rawValue])

        // The invariant: permission/action-needed kinds can never be muted.
        center.suppress(.watchedFolderAccessLost)
        center.suppress(.clipboardCaptureFailed)
        XCTAssertEqual(box.settings.suppressedNotices, [NoticeKind.oversizedImageSkipped.rawValue],
                       "a permission kind must never enter suppressedNotices")
    }

    func testSuppressClearsTheLiveAdvisory() {
        let (center, box) = makeCenter()
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.suppress(.oversizedImageSkipped)
        XCTAssertNil(center.advisory)
        XCTAssertTrue(box.settings.suppressedNotices.contains(NoticeKind.oversizedImageSkipped.rawValue))
    }

    func testAcknowledgeHidesAdvisoryWithoutMuting() {
        let (center, box) = makeCenter()
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.acknowledgeAdvisory()
        XCTAssertNil(center.advisory)
        XCTAssertTrue(box.settings.suppressedNotices.isEmpty, "Got it hides but does not mute")
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        XCTAssertNotNil(center.advisory, "an un-muted advisory returns on the next trigger")
    }

    func testResolveClearsPermission() {
        let (center, _) = makeCenter()
        let notice = UserNotice.captureFailed(reason: .storeWrite)
        center.post(notice)
        XCTAssertEqual(center.permission?.kind, .clipboardCaptureFailed)
        center.resolve(notice)
        XCTAssertNil(center.permission)
        XCTAssertNil(center.badgeSeverity)
    }

    func testDisableClipboardImageCaptureFlipsSettingAndClearsNotices() {
        let (center, box) = makeCenter()
        center.post(.oversizedImage(limitBytes: 10 * 1024 * 1024))
        center.post(.captureFailed(reason: .storeWrite))
        center.disableClipboardImageCapture()
        XCTAssertFalse(box.settings.captureClipboardImages, "capture is turned off")
        XCTAssertNil(center.advisory, "the oversize advisory is cleared")
        XCTAssertNil(center.permission, "the capture-failure notice is cleared")
    }

    // The folder-access notice's "Turn off folder watching" disables the whole screenshot
    // folder-watch feature and clears every folder notice it raised, so the user can make the
    // prompt stop for good (not just remove one folder).
    func testDisableFolderWatchingFlipsSettingAndClearsFolderNotices() {
        let (center, box) = makeCenter()
        box.settings.screenshotAutoCaptureEnabled = true
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "A"))
        center.post(.watchedFolderAccessLost(folderID: UUID(), folderDisplayName: "B"))
        center.disableFolderWatching()
        XCTAssertFalse(box.settings.screenshotAutoCaptureEnabled, "folder watching is turned off")
        XCTAssertNil(center.permission, "every folder-access notice is cleared")
        XCTAssertNil(center.badgeSeverity)
    }
}
