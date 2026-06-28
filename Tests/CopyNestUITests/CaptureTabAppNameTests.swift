// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI) && canImport(AppKit)
import XCTest
@testable import CopyNestUI

// The Capture tab shows a friendly name for each denied bundle id, falling back to the bundle id
// itself when the app is not installed (a default-list app the user never had). The real lookup is
// NSWorkspace, which a unit test can't drive, so the lookup is injectable; here we feed a lookup
// that returns nil to pin the fallback. Metadata only; the helper never touches clipboard content.
final class CaptureTabAppNameTests: XCTestCase {

    // Unknown bundle id (lookup returns nil) -> the bundle id is shown verbatim, unchanged.
    func testUnknownBundleIDFallsBackToBundleID() {
        let unknown = "com.example.not-installed.copynest-fallback-test"
        let name = CaptureTab.appDisplayName(forBundleID: unknown, lookup: { _ in nil })
        XCTAssertEqual(name, unknown, "an uninstalled app must fall back to its bundle id")
    }
}
#endif
