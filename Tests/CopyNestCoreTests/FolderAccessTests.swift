// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
@testable import CopyNestCore

/// `isAccessible` is the capability test the "Grant Access…" flow and the watcher both use to
/// decide resolve-the-notice vs. it-still-failed. It must say true for a real folder bookmark and
/// false for one that can't resolve, so a verified grant clears the notice and a dead one shows the
/// error instead of silently leaving it up.
final class FolderAccessTests: XCTestCase {
    func testIsAccessibleTrueForRealDirectoryBookmark() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("copynest-access-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tmp) }

        let bookmark = try FolderAccess.makeBookmark(for: tmp)
        XCTAssertTrue(FolderAccess.isAccessible(bookmark: bookmark),
                      "a real, listable folder bookmark must verify as accessible")
    }

    func testIsAccessibleFalseForUnresolvableBookmark() {
        // The bogus blob the watcher tests use to force the access-lost path: it can't resolve, so
        // isAccessible must be false (grant-verify then keeps the notice and shows the error).
        XCTAssertFalse(FolderAccess.isAccessible(bookmark: Data([0xDE, 0xAD, 0xBE, 0xEF])),
                       "an unresolvable bookmark must not verify as accessible")
    }

    func testIsAccessibleFalseAfterDirectoryRemoved() throws {
        let tmp = FileManager.default.temporaryDirectory
            .appendingPathComponent("copynest-access-gone-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        let bookmark = try FolderAccess.makeBookmark(for: tmp)
        try FileManager.default.removeItem(at: tmp)

        XCTAssertFalse(FolderAccess.isAccessible(bookmark: bookmark),
                       "a bookmark to a folder that no longer lists must verify as not accessible")
    }
}
#endif
