// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// `PasteboardUTI.fileExtension` (fix #9): the UTI -> extension mapping that builds a
/// clipboard image's display name ("Image.<ext>"). Pins the image types CopyNest captures.
final class PasteboardUTITests: XCTestCase {
    func testImageUTIsMapToExpectedExtensions() {
        XCTAssertEqual(PasteboardUTI.fileExtension(forUTI: PasteboardUTI.png), "png")
        XCTAssertEqual(PasteboardUTI.fileExtension(forUTI: PasteboardUTI.tiff), "tiff")
        // UTType resolves public.jpeg to the system-preferred "jpeg" (not "jpg"); both are valid.
        XCTAssertEqual(PasteboardUTI.fileExtension(forUTI: "public.jpeg"), "jpeg")
        XCTAssertEqual(PasteboardUTI.fileExtension(forUTI: "public.heic"), "heic")
        XCTAssertEqual(PasteboardUTI.fileExtension(forUTI: "com.compuserve.gif"), "gif")
    }

    func testUnknownUTIHasNoExtension() {
        XCTAssertNil(PasteboardUTI.fileExtension(forUTI: "ai.copynest.not-a-type"))
    }
}
