// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The pure paste/copy log-line builders. The no-content invariant lives here so it is provable
/// without a live AppDelegate: a credential line names only the target app, never the plaintext and
/// never even the byte size.
final class LogMessageTests: XCTestCase {
    private let secret = "ghp_" + String(repeating: "A", count: 40)

    // Test 2 (RELEASE BLOCKER): a concealed paste logs no payload AND no size.
    func testPastingASecretLogsNoPayloadAndNoSize() {
        let request = PasteRequest(formats: [], plainText: secret, concealed: true, sourceBundleID: nil)
        let message = LogMessage.paste(request: request, targetApp: "VS Code")
        XCTAssertEqual(message, "Pasted a credential to VS Code")
        XCTAssertFalse(message.contains(secret), "a paste line must never carry the secret plaintext")
        XCTAssertFalse(message.contains(where: \.isNumber), "a credential paste discloses no byte size")
    }

    func testNonConcealedPasteCarriesByteSize() {
        let text = "hello"
        let request = PasteRequest(formats: [], plainText: text, concealed: false, sourceBundleID: nil)
        let message = LogMessage.paste(request: request, targetApp: "Notes")
        XCTAssertEqual(message, "Pasted to Notes · \(text.utf8.count) bytes")
    }

    func testCopyToClipboardMirrorsPasteDiscipline() {
        let concealed = PasteRequest(formats: [], plainText: secret, concealed: true, sourceBundleID: nil)
        XCTAssertEqual(LogMessage.copyToClipboard(request: concealed), "Copied a credential to clipboard")
        XCTAssertFalse(LogMessage.copyToClipboard(request: concealed).contains(secret))

        let plain = PasteRequest(formats: [], plainText: "abc", concealed: false, sourceBundleID: nil)
        XCTAssertEqual(LogMessage.copyToClipboard(request: plain), "Copied to clipboard · 3 bytes")
    }
}
