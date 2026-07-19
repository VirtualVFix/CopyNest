// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The pure settings-change diff that the single update(settings:) choke point emits. Metadata only
/// (field name + new value, deny-list counts, folder names), never content.
final class AppSettingsChangeMessagesTests: XCTestCase {
    // Test 17: no change yields no messages (launch hydration stays silent).
    func testNoChangeYieldsNoMessages() {
        XCTAssertEqual(AppSettings.default.changeMessages(since: .default), [])
    }

    // Test 16: every user-facing field, mutated one at a time, produces exactly one line - no
    // mutation is silent. The "nothing missed" guard: a new field added to AppSettings without a
    // changeMessages entry fails here. suppressedNotices is the one documented exception (the notice
    // trail records the suppress action), tested separately below.
    func testChangeMessagesCoversEveryField() {
        func assertOneLine(_ mutate: (inout AppSettings) -> Void, _ label: String) {
            var changed = AppSettings.default
            mutate(&changed)
            let messages = changed.changeMessages(since: .default)
            XCTAssertEqual(messages.count, 1, "\(label) must produce exactly one line, got \(messages)")
            XCTAssertTrue(messages.first?.hasPrefix("Setting changed: ") == true, "\(label): \(messages)")
        }

        assertOneLine({ $0.maxItems = 999 }, "maxItems")
        assertOneLine({ $0.maxImageBytes = 1 }, "maxImageBytes")
        assertOneLine({ $0.maxInlineTextBytes = 1 }, "maxInlineTextBytes")
        assertOneLine({ $0.autoPasteEnabled.toggle() }, "autoPasteEnabled")
        assertOneLine({ $0.requireTouchIDOnOpen.toggle() }, "requireTouchIDOnOpen")
        assertOneLine({ $0.requireTouchIDForCredentials.toggle() }, "requireTouchIDForCredentials")
        assertOneLine({ $0.maskWhileRecording.toggle() }, "maskWhileRecording")
        assertOneLine({ $0.idleLockSeconds = 99 }, "idleLockSeconds")
        assertOneLine({ $0.categoryTTLs[.text] = .days(99) }, "categoryTTLs")
        assertOneLine({ $0.deniedBundleIDs.insert("com.example.app") }, "deniedBundleIDs")
        assertOneLine({ $0.syncEnabled.toggle() }, "syncEnabled")
        assertOneLine({ $0.syncedCategories.insert(.other) }, "syncedCategories")
        assertOneLine({ $0.pollingIdleHz = 9 }, "pollingIdleHz")
        assertOneLine({ $0.pollingBoostHz = 9 }, "pollingBoostHz")
        assertOneLine({ $0.pollingBoostSeconds = 9 }, "pollingBoostSeconds")
        assertOneLine({ $0.screenshotAutoCaptureEnabled.toggle() }, "screenshotAutoCaptureEnabled")
        assertOneLine({ $0.watchedFolders.append(WatchedFolder(displayName: "Inbox", bookmarkData: nil)) }, "watchedFolders")
        assertOneLine({ $0.captureClipboardImages.toggle() }, "captureClipboardImages")
        assertOneLine({ $0.launchAtLogin.toggle() }, "launchAtLogin")
        assertOneLine({ $0.previewPaneEnabled.toggle() }, "previewPaneEnabled")
        assertOneLine({ $0.rowDensity = .compact }, "rowDensity")
        assertOneLine({ $0.typeIndicator = .bar }, "typeIndicator")
        assertOneLine({ $0.inlineActions.toggle() }, "inlineActions")
        assertOneLine({ $0.quickStripMode.toggle() }, "quickStripMode")
        assertOneLine({ $0.pasteOnSelect.toggle() }, "pasteOnSelect")
        assertOneLine({ $0.captureAnimationEnabled.toggle() }, "captureAnimationEnabled")
        assertOneLine({ $0.captureAnimationCategories.remove(.text) }, "captureAnimationCategories")
        assertOneLine({ $0.ocrImageText.toggle() }, "ocrImageText")
        assertOneLine({ $0.showUpdateNotesOnLaunch.toggle() }, "showUpdateNotesOnLaunch")
        assertOneLine({ $0.menuRecentItemCount = 10 }, "menuRecentItemCount")
        assertOneLine({ $0.secretMaskStyle = .showTail }, "secretMaskStyle")
        assertOneLine({ $0.showRealSecretSize.toggle() }, "showRealSecretSize")
    }

    // Tripwire that makes the "every field is logged" guarantee self-defending. The coverage test
    // above enumerates fields by hand, so a newly added field with no changeMessages entry would
    // silently not log AND not be caught there. This pins the stored-property count via Mirror so
    // adding/removing a field forces a conscious update.
    //
    // If this trips, a field was added/removed. Update AppSettings.changeMessages(since:) AND
    // testChangeMessagesCoversEveryField, then update this count. Settings changes must be logged
    // (feature-16, metadata only).
    func testAppSettingsFieldCountTripwireForChangeLogging() {
        let fieldCount = Mirror(reflecting: AppSettings.default).children.count
        XCTAssertEqual(fieldCount, 33, "AppSettings stored-property count changed; see the comment above")
    }

    // suppressedNotices is deliberately NOT emitted here (the notice trail records the suppress).
    func testSuppressedNoticesChangeIsNotEmitted() {
        var changed = AppSettings.default
        changed.suppressedNotices.insert(NoticeKind.oversizedImageSkipped.rawValue)
        XCTAssertEqual(changed.changeMessages(since: .default), [],
                       "the suppress action is logged via the notice trail, not the settings diff")
    }

    // Test 18: deny-list / watched-folder edits report counts or display names, never content.
    func testChangeMessagesAreMetadataOnly() {
        var changed = AppSettings.default
        changed.deniedBundleIDs.insert("com.acme.app")
        changed.watchedFolders.append(WatchedFolder(displayName: "Receipts", bookmarkData: nil))
        let messages = changed.changeMessages(since: .default)
        XCTAssertTrue(messages.contains("Setting changed: Deny list +1 -0"), "\(messages)")
        XCTAssertTrue(messages.contains("Setting changed: Watched folder added Receipts"), "\(messages)")
    }

    // Two readable shapes worth pinning.
    func testReadableMessageShapes() {
        var changed = AppSettings.default
        changed.maxItems = 500
        XCTAssertEqual(changed.changeMessages(since: .default), ["Setting changed: History limit 25 to 500"])

        var off = AppSettings.default
        off.captureClipboardImages = false
        XCTAssertEqual(off.changeMessages(since: .default), ["Setting changed: Clipboard image capture off"])
    }

    // ui-14, test 16: muting one animated category logs the count form (metadata only, never the
    // category content), mirroring the syncedCategories line.
    func testAnimatedCategoriesReadableShape() {
        var changed = AppSettings.default
        changed.captureAnimationCategories.remove(.credential)
        XCTAssertEqual(changed.changeMessages(since: .default),
                       ["Setting changed: Animated categories +0 -1"])
    }
}
