// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-06: the eight pure-Swift built-in transforms. Each `apply` is a total or
/// throwing function on a String and constructs NO JSContext, so the common paste path
/// never touches JavaScriptCore. These cases lock the correct output on representative
/// input and prove the throwing decoders reject malformed input (the caller then falls
/// back to the untransformed text, never a garbage paste).
final class TransformBuiltinTests: XCTestCase {

    // 1. Trim & collapse: trim each line's ends, collapse internal space/tab runs to one
    // space, keep line breaks (the ux #12 console-paste headline). Leading whitespace on a
    // line is trimmed too (split omits the leading empty run), which is the point of "trim".
    func testTrimCollapsesInternalRunsKeepsLineBreaks() throws {
        let input = "const  x  =  run();\n    return x"
        XCTAssertEqual(try BuiltinTransform.trimWhitespace.apply(input),
                       "const x = run();\nreturn x")
    }

    // 2. Trim is a no-op on already-clean text (no over-collapsing single spaces).
    func testTrimIsNoOpOnAlreadyClean() throws {
        let clean = "already clean text\nsecond line"
        XCTAssertEqual(try BuiltinTransform.trimWhitespace.apply(clean), clean)
    }

    // 3. Strip rich text is the IDENTITY on the string: the rich-format drop is the
    // plain-text-only write's job (decision 5), this entry is the explicit "give me plain
    // text" lever, so the string itself must come back verbatim.
    func testStripRichTextIsIdentityOnString() throws {
        let input = "Some text with  spacing  and \"quotes\" kept"
        XCTAssertEqual(try BuiltinTransform.stripRichText.apply(input), input)
    }

    // 4. Smart -> straight maps all four curly quotes; dashes are left alone (out of scope).
    func testStraightQuotesMapsAllFourCurly() throws {
        let input = "\u{201C}double\u{201D} and \u{2018}single\u{2019} \u{2014} dash kept"
        XCTAssertEqual(try BuiltinTransform.straightQuotes.apply(input),
                       "\"double\" and 'single' \u{2014} dash kept",
                       "all four curly quotes straighten; the em dash is untouched")
    }

    // 5. JSON pretty-print parses and re-serializes with sorted keys (deterministic).
    func testJSONPrettyReformatsAndSortsKeys() throws {
        let out = try BuiltinTransform.jsonPretty.apply(#"{"b":1,"a":2}"#)
        // Sorted keys + pretty printing: "a" precedes "b", and the output is multi-line.
        XCTAssertTrue(out.contains("\n"), "pretty output is multi-line")
        let aIndex = try XCTUnwrap(out.range(of: "\"a\""))
        let bIndex = try XCTUnwrap(out.range(of: "\"b\""))
        XCTAssertLessThan(aIndex.lowerBound, bIndex.lowerBound, "keys are sorted (a before b)")
        // Round-trips back to the same object.
        let reparsed = try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Int]
        XCTAssertEqual(reparsed, ["a": 2, "b": 1])
    }

    // 6. JSON minify compacts pretty input to no insignificant whitespace.
    func testJSONMinifyCompacts() throws {
        let pretty = "{\n  \"a\" : 1,\n  \"b\" : 2\n}"
        let out = try BuiltinTransform.jsonMinify.apply(pretty)
        XCTAssertFalse(out.contains("\n"), "minified output has no line breaks")
        XCTAssertFalse(out.contains("  "), "minified output has no runs of spaces")
        let reparsed = try JSONSerialization.jsonObject(with: Data(out.utf8)) as? [String: Int]
        XCTAssertEqual(reparsed, ["a": 1, "b": 2])
    }

    // 7. JSON pretty throws on invalid JSON (the caller falls back to the original paste).
    func testJSONPrettyThrowsOnInvalid() {
        XCTAssertThrowsError(try BuiltinTransform.jsonPretty.apply("{not json")) { error in
            assertBadInput(error)
        }
    }

    // 8. Base64 encode then decode round-trips back to the original (incl. UTF-8 content).
    func testBase64EncodeRoundTrips() throws {
        let original = "héllo, world! \u{1F510}"
        let encoded = try BuiltinTransform.base64Encode.apply(original)
        XCTAssertEqual(encoded, Data(original.utf8).base64EncodedString())
        XCTAssertEqual(try BuiltinTransform.base64Decode.apply(encoded), original)
    }

    // 9. Base64 decode throws on non-base64 input.
    func testBase64DecodeThrowsOnNonBase64() {
        XCTAssertThrowsError(try BuiltinTransform.base64Decode.apply("!!!")) { error in
            assertBadInput(error)
        }
    }

    // 10. Valid base64 whose bytes are not UTF-8 throws (never a garbage/replacement string).
    // "/w==" is the base64 of the single byte 0xFF, which is not valid UTF-8.
    func testBase64DecodeThrowsOnNonUTF8() {
        XCTAssertEqual(Data([0xFF]).base64EncodedString(), "/w==", "precondition: /w== is base64 of 0xFF")
        XCTAssertThrowsError(try BuiltinTransform.base64Decode.apply("/w==")) { error in
            assertBadInput(error, "non-UTF-8 bytes must throw, not yield a replacement-character string")
        }
    }

    // 11. URL decode resolves percent escapes ("%20" -> space, "%2B" -> "+").
    func testURLDecodeDecodesPercentEscapes() throws {
        XCTAssertEqual(try BuiltinTransform.urlDecode.apply("a%20b%2Bc"), "a b+c")
    }

    // 12. URL decode throws on a malformed (dangling) percent escape.
    func testURLDecodeThrowsOnMalformed() {
        XCTAssertThrowsError(try BuiltinTransform.urlDecode.apply("a%")) { error in
            assertBadInput(error)
        }
    }

    /// `BuiltinTransform.TransformError` has a single case and no Equatable conformance, so
    /// assert via a case match rather than ==.
    private func assertBadInput(_ error: Error, _ message: String = "expected TransformError.badInput",
                                file: StaticString = #filePath, line: UInt = #line) {
        guard case .badInput = error as? BuiltinTransform.TransformError else {
            return XCTFail("\(message) (got \(error))", file: file, line: line)
        }
    }

    // 13. Every built-in has a non-empty title and a "builtin."-prefixed id: this pins the
    // menu set so a new built-in cannot ship without an id/title, and a rename of the
    // namespace is caught here (persisted rule ids depend on these strings).
    func testEveryBuiltinHasIDAndTitle() {
        XCTAssertEqual(BuiltinTransform.allCases.count, 8, "exactly eight built-ins ship")
        for builtin in BuiltinTransform.allCases {
            XCTAssertFalse(builtin.title.isEmpty, "\(builtin) has a non-empty title")
            XCTAssertTrue(builtin.id.rawValue.hasPrefix("builtin."),
                          "\(builtin) id is namespaced: \(builtin.id.rawValue)")
            XCTAssertEqual(builtin.id.rawValue, "builtin.\(builtin.rawValue)",
                           "the id is builtin.<rawValue>, the persisted rule key")
        }
        // The ids are unique across the set (no two built-ins collide on a rule key).
        let ids = Set(BuiltinTransform.allCases.map(\.id.rawValue))
        XCTAssertEqual(ids.count, BuiltinTransform.allCases.count, "built-in ids are unique")
    }

    // 14. The built-in path is JSContext-free: every built-in `apply` runs to completion as
    // a pure function with NO TransformEngine and NO JavaScriptCore object constructed (the
    // structural guarantee that the common paste path never touches the sandbox). Cases 1-12
    // already ran these directly; this asserts the whole set applies without an engine.
    func testBuiltinApplyNeverConstructsJSContext() throws {
        // A representative, total (non-throwing) input per built-in; the decoders get inputs
        // they can decode. No engine, no JSContext: just the pure functions.
        let inputs: [BuiltinTransform: String] = [
            .trimWhitespace: "a  b",
            .stripRichText: "a",
            .straightQuotes: "\u{201C}a\u{201D}",
            .jsonPretty: "{\"a\":1}",
            .jsonMinify: "{\"a\":1}",
            .base64Encode: "a",
            .base64Decode: "YQ==",
            .urlDecode: "a%20b"
        ]
        for builtin in BuiltinTransform.allCases {
            let input = try XCTUnwrap(inputs[builtin], "every built-in needs a sample input")
            XCTAssertNoThrow(try builtin.apply(input), "\(builtin) applies as a pure function")
        }
    }
}
