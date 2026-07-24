// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

final class UserNoticeTests: XCTestCase {
    // A store-write failure can hit ANY clip (text included), so its copy must not claim
    // "Screenshot". Only the image-read failure is screenshot-specific. This pins the
    // distinction the title/actions branch on (a store write offers no image-only remedy).
    func testCaptureFailedTitleDistinguishesStoreWriteFromUnreadable() {
        let storeWrite = UserNotice.captureFailed(reason: .storeWrite)
        XCTAssertEqual(storeWrite.title, "Couldn't save to history")
        XCTAssertFalse(storeWrite.title.contains("Screenshot"),
                       "a store-write failure can be a text clip; it must not say Screenshot")
        XCTAssertFalse(storeWrite.isUnreadableImageFailure,
                       "a store write has no image-only remedy, so no Disable-capture action")

        let unreadable = UserNotice.captureFailed(reason: .unreadable)
        XCTAssertEqual(unreadable.title, "Screenshot not captured")
        XCTAssertTrue(unreadable.isUnreadableImageFailure)
    }

    func testCaptureFailedMessageMatchesReason() {
        XCTAssertTrue(UserNotice.captureFailed(reason: .storeWrite).message.contains("history"))
        XCTAssertTrue(UserNotice.captureFailed(reason: .unreadable).message.contains("read the image"))
    }

    // A notice carries metadata only: no clipboard content reaches title/message. The oversize
    // copy shows the cap (not the real image size) and an optional source display name.
    func testOversizedTitleAndMessageAreMetadataOnly() {
        let one = UserNotice.oversizedImage(limitBytes: 10 * 1024 * 1024, sourceApp: "Shottr")
        XCTAssertEqual(one.title, "Screenshot not saved")
        XCTAssertTrue(one.message.contains("from Shottr"))
        XCTAssertTrue(one.message.contains("MB"), "the cap is shown, not the real image size")

        let coalesced = UserNotice(kind: .oversizedImageSkipped,
                                   detail: .oversizedImage(limitBytes: 10 * 1024 * 1024, sourceApp: nil),
                                   count: 3)
        XCTAssertEqual(coalesced.title, "3 items not captured")
    }

    // fix-19: the text-only nothing-fits advisory mirrors the image one's metadata-only contract.
    // Its title says "Copy", never "Screenshot" (a text-only copy is not an image), and its message
    // shows the CAP + optional source display name, never the copy's real size (the detail has no
    // real-size field: `.oversizedText(limitBytes:sourceApp:)` carries only those two, by construction).
    func testOversizedTextTitleAndMessageAreMetadataOnly() {
        let one = UserNotice.oversizedText(limitBytes: 64, sourceApp: "Safari")
        XCTAssertEqual(one.kind, .oversizedTextSkipped)
        XCTAssertEqual(one.title, "Copy not saved", "a text-only copy is not a Screenshot")
        XCTAssertTrue(one.message.contains("from Safari"))
        XCTAssertTrue(one.message.contains("64"), "the cap is shown, not the real copy size")
        guard case .oversizedText(let limitBytes, let sourceApp) = one.detail else {
            return XCTFail("expected the oversizedText detail")
        }
        XCTAssertEqual(limitBytes, 64)
        XCTAssertEqual(sourceApp, "Safari")

        let noSource = UserNotice.oversizedText(limitBytes: 64)
        XCTAssertFalse(noSource.message.contains("from"), "no source -> no ' from …' clause, still no content")

        let coalesced = UserNotice(kind: .oversizedTextSkipped,
                                   detail: .oversizedText(limitBytes: 64, sourceApp: nil),
                                   count: 3)
        XCTAssertEqual(coalesced.title, "3 items not captured")
    }
}
