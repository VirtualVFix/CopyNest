// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-06: THE security invariant, at the engine entry. `transformedPaste` is the one
/// place a transform meets a PasteRequest, and it must:
///   - return the ORIGINAL bytes UNTOUCHED for a `concealed == true` request, so a
///     credential's plaintext reaches the pasteboard unmodified with ConcealedType intact
///     (the done-criterion: credential items are never transformed),
///   - rebuild a non-concealed request as PLAIN-TEXT-ONLY (the transformed string as
///     public.utf8-plain-text, rich/image formats dropped because they no longer match),
///   - FALL BACK to the original on a throwing/failing transform (no alert, no partial
///     write), and on a request with no plain text to transform,
///   - preserve `sourceBundleID` so attribution survives a transform.
/// The transform output is in-memory only and never persists; this layer builds a transient
/// PasteRequest and touches no store (the store path is unchanged and not exercised here).
final class TransformEngineConcealedTests: XCTestCase {

    private let plainUTI = PasteboardUTI.utf8PlainText

    /// A request with a plain-text payload plus an extra rich format, so the plain-text-only
    /// rebuild is observable (the rich format must be dropped). `concealed`/`sourceBundleID`
    /// are parameters because the cases vary them.
    private func textRequest(
        _ text: String,
        concealed: Bool,
        sourceBundleID: String? = nil,
        extraRich: Bool = true
    ) -> PasteRequest {
        var formats: [PasteRequest.Format] = [
            PasteRequest.Format(uti: plainUTI, data: Data(text.utf8))
        ]
        if extraRich {
            formats.append(PasteRequest.Format(uti: "public.rtf", data: Data("{\\rtf1}".utf8)))
        }
        return PasteRequest(formats: formats, plainText: text, concealed: concealed, sourceBundleID: sourceBundleID)
    }

    /// The always-runs uppercase transform, so a "did it transform?" check is unambiguous.
    private var upper: Transform {
        .userScript(UserScript(name: "upper", source: "function transform(i){ return i.toUpperCase() }", enabled: true))
    }

    // 1. THE invariant: a concealed request through ANY transform returns the ORIGINAL bytes,
    // untransformed. Assert the plainText and EVERY format's bytes equal the input exactly.
    func testConcealedRequestReturnedUntransformed() async throws {
        let engine = TransformEngine()
        let secret = "ghp_aSecretTokenValue000000000000000000"
        let request = textRequest(secret, concealed: true, sourceBundleID: "com.example.pw")

        let result = await engine.transformedPaste(request, transform: upper)

        XCTAssertEqual(result.plainText, secret, "a concealed credential's plaintext is unchanged (not uppercased)")
        XCTAssertTrue(result.concealed, "the concealed flag is preserved so ConcealedType is re-stamped")
        XCTAssertEqual(result.formats.count, request.formats.count, "all original formats survive (none dropped)")
        XCTAssertEqual(result.formats.map(\.uti), request.formats.map(\.uti), "the original format UTIs are intact")
        for (got, original) in zip(result.formats, request.formats) {
            XCTAssertEqual(got.data, original.data, "each format's bytes are the original, byte for byte")
        }
        XCTAssertEqual(result.sourceBundleID, request.sourceBundleID)
    }

    // 2. A non-concealed request IS transformed and rebuilt plain-text-only: the output text
    // as public.utf8-plain-text, concealed == false, the rich format DROPPED.
    func testNonConcealedRequestIsTransformedPlainTextOnly() async throws {
        let engine = TransformEngine()
        let request = textRequest("hello", concealed: false)

        let result = await engine.transformedPaste(request, transform: upper)

        XCTAssertEqual(result.plainText, "HELLO", "the transform ran on a non-concealed request")
        XCTAssertFalse(result.concealed, "a transformed paste is not concealed")
        XCTAssertEqual(result.formats.count, 1, "rich/image formats are dropped: plain-text-only")
        XCTAssertEqual(result.formats.first?.uti, plainUTI, "the single surviving format is plain text")
        XCTAssertEqual(result.formats.first?.data, Data("HELLO".utf8), "the plain-text bytes are the transformed string")
    }

    // 3. A throwing transform falls back to the ORIGINAL request (no partial write): JSON
    // pretty-print over invalid JSON throws inside the engine, so the original comes back.
    func testTransformThrowFallsBackToOriginal() async throws {
        let engine = TransformEngine()
        let badJSON = "{not valid json"
        let request = textRequest(badJSON, concealed: false)

        let result = await engine.transformedPaste(request, transform: .builtin(.jsonPretty))

        XCTAssertEqual(result.plainText, badJSON, "an invalid-JSON transform falls back to the original text")
        XCTAssertEqual(result.formats.count, request.formats.count, "fallback returns the original request unchanged")
        XCTAssertEqual(result.formats.map(\.uti), request.formats.map(\.uti),
                       "the original formats (incl. rich) survive a failed transform")
    }

    // 4. A request with no plainText (e.g. an image-only clip) returns the original: there is
    // nothing to transform, and an image must not be coerced into a (wrong) plain-text write.
    func testNilPlainTextReturnsOriginal() async throws {
        let engine = TransformEngine()
        let imageOnly = PasteRequest(
            formats: [PasteRequest.Format(uti: PasteboardUTI.png, data: Data([0x89, 0x50, 0x4E, 0x47]))],
            plainText: nil,
            concealed: false,
            sourceBundleID: "com.example.shot"
        )

        let result = await engine.transformedPaste(imageOnly, transform: upper)

        XCTAssertNil(result.plainText, "no plain text to transform: the request is returned as-is")
        XCTAssertEqual(result.formats.count, 1)
        XCTAssertEqual(result.formats.first?.uti, PasteboardUTI.png, "the image format is untouched")
        XCTAssertEqual(result.formats.first?.data, Data([0x89, 0x50, 0x4E, 0x47]))
    }

    // 5. The rebuilt (non-concealed) request preserves sourceBundleID, so the originating-app
    // attribution (the nspasteboard.org source marker) survives a transform.
    func testTransformedRequestKeepsSourceBundleID() async throws {
        let engine = TransformEngine()
        let request = textRequest("data", concealed: false, sourceBundleID: "com.tinyspeck.slackmacgap")

        let result = await engine.transformedPaste(request, transform: upper)

        XCTAssertEqual(result.plainText, "DATA", "precondition: the transform ran")
        XCTAssertEqual(result.sourceBundleID, "com.tinyspeck.slackmacgap",
                       "attribution survives a transform")
    }
}
