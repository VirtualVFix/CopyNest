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

    // Every user-facing field's label and mutation, shared by the "one line per field" coverage
    // test and the fix-25 "removed field never leaks" regression test below, so the field list
    // (and the job of keeping it in sync with AppSettings) lives in exactly one place.
    private static let everyFieldMutation: [(label: String, mutate: @Sendable (inout AppSettings) -> Void)] = [
        ("maxItems", { $0.maxItems = 999 }),
        ("maxImageBytes", { $0.maxImageBytes = 1 }),
        ("maxInlineTextBytes", { $0.maxInlineTextBytes = 1 }),
        ("autoPasteEnabled", { $0.autoPasteEnabled.toggle() }),
        ("requireTouchIDOnOpen", { $0.requireTouchIDOnOpen.toggle() }),
        ("requireTouchIDForCredentials", { $0.requireTouchIDForCredentials.toggle() }),
        ("maskWhileRecording", { $0.maskWhileRecording.toggle() }),
        ("idleLockSeconds", { $0.idleLockSeconds = 99 }),
        ("categoryTTLs", { $0.categoryTTLs[.text] = .days(99) }),
        ("deniedBundleIDs", { $0.deniedBundleIDs.insert("com.example.app") }),
        ("syncEnabled", { $0.syncEnabled.toggle() }),
        ("syncedCategories", { $0.syncedCategories.insert(.other) }),
        ("pollingIdleHz", { $0.pollingIdleHz = 9 }),
        ("pollingBoostHz", { $0.pollingBoostHz = 9 }),
        ("pollingBoostSeconds", { $0.pollingBoostSeconds = 9 }),
        ("screenshotAutoCaptureEnabled", { $0.screenshotAutoCaptureEnabled.toggle() }),
        ("watchedFolders", { $0.watchedFolders.append(WatchedFolder(displayName: "Inbox", bookmarkData: nil)) }),
        ("captureClipboardImages", { $0.captureClipboardImages.toggle() }),
        ("launchAtLogin", { $0.launchAtLogin.toggle() }),
        ("previewPaneEnabled", { $0.previewPaneEnabled.toggle() }),
        ("rowDensity", { $0.rowDensity = .compact }),
        ("typeIndicator", { $0.typeIndicator = .bar }),
        ("inlineActions", { $0.inlineActions.toggle() }),
        ("quickStripMode", { $0.quickStripMode.toggle() }),
        ("pasteOnSelect", { $0.pasteOnSelect.toggle() }),
        ("captureAnimationEnabled", { $0.captureAnimationEnabled.toggle() }),
        ("captureAnimationCategories", { $0.captureAnimationCategories.remove(.text) }),
        ("ocrImageText", { $0.ocrImageText.toggle() }),
        ("showUpdateNotesOnLaunch", { $0.showUpdateNotesOnLaunch.toggle() }),
        ("menuRecentItemCount", { $0.menuRecentItemCount = 10 }),
        ("secretMaskStyle", { $0.secretMaskStyle = .showTail })
    ]

    // Test 16: every user-facing field, mutated one at a time, produces exactly one line - no
    // mutation is silent. The "nothing missed" guard: a new field added to AppSettings without a
    // changeMessages entry fails here. suppressedNotices is the one documented exception (the notice
    // trail records the suppress action), tested separately below.
    func testChangeMessagesCoversEveryField() {
        for (label, mutate) in Self.everyFieldMutation {
            var changed = AppSettings.default
            mutate(&changed)
            let messages = changed.changeMessages(since: .default)
            XCTAssertEqual(messages.count, 1, "\(label) must produce exactly one line, got \(messages)")
            XCTAssertTrue(messages.first?.hasPrefix("Setting changed: ") == true, "\(label): \(messages)")
        }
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
        XCTAssertEqual(fieldCount, 32, "AppSettings stored-property count changed; see the comment above")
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

    // fix-25: the removed "Show real secret length" toggle must never re-appear in the change
    // trail. testChangeMessagesCoversEveryField already pins "exactly one line per field"; this
    // pins the other half of the fix-25 done-criterion (no LOG line renders a secret's length).
    // Flipping EVERY field at once (via the shared list above) so every possible line is emitted,
    // then asserting none mentions the removed field. Anti-regression: re-adding a
    // `bool("Show real secret length", ...)` entry (or any secret-length disclosure) trips this.
    func testChangeMessagesNeverMentionsTheRemovedRealSecretSizeField() {
        var changed = AppSettings.default
        for (_, mutate) in Self.everyFieldMutation {
            mutate(&changed)
        }

        let joined = changed.changeMessages(since: .default).joined(separator: "\n").lowercased()
        XCTAssertFalse(joined.isEmpty, "flipping every field must emit lines")
        XCTAssertFalse(joined.contains("secret length"),
                       "no change line may render a secret's length (fix-25)")
        XCTAssertFalse(joined.contains("showrealsecretsize"),
                       "the removed field name must never appear in the change trail")
    }
}
