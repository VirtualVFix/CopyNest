// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import CryptoKit
import GRDB
@testable import CopyNestCore

/// Covers `HistoryQuery.pasteRequest(for:)` (infra-02): decrypting a row's full content
/// for pasting, and flagging secrets `concealed` so the re-placed clipboard gets the
/// ConcealedType marker. Mirrors the preview-test harness (in-memory store, one shared
/// CryptoBox for the real seal -> store -> open round-trip).
final class HistoryQueryPasteRequestTests: ClipStoreTestCase {

    func testPlainTextRowDecryptsToOriginalContent() async throws {
        let id = try await insertTextItem("paste me", sourceBundleID: "com.example.editor")
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)

        XCTAssertEqual(request.plainText, "paste me")
        XCTAssertEqual(request.formats.count, 1)
        XCTAssertEqual(request.formats.first?.uti, PasteboardUTI.utf8PlainText)
        XCTAssertEqual(request.formats.first?.data, Data("paste me".utf8))
        XCTAssertEqual(request.sourceBundleID, "com.example.editor")
        XCTAssertFalse(request.concealed)
    }

    func testCredentialRowIsConcealedButStillDecrypts() async throws {
        // A credential is pasteable (the user chose it), but must be flagged concealed
        // so the downstream write marks it ConcealedType.
        let id = try await insertTextItem("ghp_secrettoken", primaryType: .credential)
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)

        XCTAssertTrue(request.concealed)
        XCTAssertEqual(request.plainText, "ghp_secrettoken")
    }

    func testRedactedRowIsConcealed() async throws {
        let id = try await insertTextItem("masked", primaryType: .text, redacted: true)
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)
        XCTAssertTrue(request.concealed)
    }

    func testCredentialShapedLabelIsConcealed() async throws {
        let id = try await insertTextItem("token", primaryType: .text, labels: [.githubPAT])
        let result = try await query.pasteRequest(for: id)
        let request = try XCTUnwrap(result)
        XCTAssertTrue(request.concealed)
    }

    func testMissingRowReturnsNil() async throws {
        let request = try await query.pasteRequest(for: UUID())
        XCTAssertNil(request)
    }
}
