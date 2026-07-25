// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
@testable import CopyNestCore

/// fix-22 item 2 (os_log lines include the raw UTI list). The skip/failure os_log lines
/// interpolate `types.joined(separator: ",")` with `privacy: .public`; third-party apps control
/// their custom UTI strings, which can embed identifying values, so the raw list must not reach
/// the unified log. The app-log path already omits types (see `LogMessage.skip`); the os_log
/// lines must match that discipline: log the COUNT plus only allowlisted well-known UTIs, never a
/// raw custom/third-party UTI string.
///
/// The os_log interpolation is inline, so these drive the pure formatter the fix will EXTRACT --
/// `CaptureCoordinator.loggableTypes(_:) -> LoggableTypes { count, known }`. That symbol does not
/// exist yet, so this file is COMPILE-FAIL red until the green step adds it and routes both os_log
/// lines through it.
final class CaptureCoordinatorLogRedactionTests: XCTestCase {

    // Every allowlisted well-known UTI passes through by name, and the count is the total.
    func testKnownUTIsPassThroughAndCountIsTotal() {
        let types = [
            PasteboardUTI.utf8PlainText,
            PasteboardUTI.png,
            PasteboardUTI.tiff,
            PasteboardMarker.concealed.rawValue,   // org.nspasteboard.ConcealedType
        ]
        let summary = CaptureCoordinator.loggableTypes(types)

        XCTAssertEqual(summary.count, types.count, "the total count is always present")
        XCTAssertEqual(Set(summary.known), Set(types),
                       "every well-known UTI passes through the allowlist by name")
    }

    // A custom/third-party UTI (bundle-id-shaped, and here embedding an identifying value) is
    // counted but NEVER named: it appears in neither `known` nor any joined rendering of it.
    func testCustomUTIIsCountedButNeverNamed() {
        let custom = "com.thirdparty.app.user-a1b2c3-secret"
        let types = [PasteboardUTI.png, custom]
        let summary = CaptureCoordinator.loggableTypes(types)

        XCTAssertEqual(summary.count, 2, "the custom UTI still counts toward the total")
        XCTAssertEqual(summary.known, [PasteboardUTI.png], "only the allowlisted UTI is named")
        XCTAssertFalse(summary.known.contains(custom), "a custom UTI string is never named")
        XCTAssertFalse(summary.known.joined(separator: ",").contains("secret"),
                       "no third-party UTI substring survives into the loggable rendering")
    }

    // An all-custom list yields the count with an empty allowlist: nothing nameable, count intact.
    func testAllCustomYieldsCountWithEmptyKnown() {
        let summary = CaptureCoordinator.loggableTypes(["com.a.b.Type", "com.c.d.Other"])

        XCTAssertEqual(summary.count, 2, "the count reflects every advertised type")
        XCTAssertTrue(summary.known.isEmpty, "no custom UTI is ever named")
    }

    // The empty type list is the boundary: count 0, nothing named, no crash.
    func testEmptyTypesYieldZeroCountEmptyKnown() {
        let summary = CaptureCoordinator.loggableTypes([])

        XCTAssertEqual(summary.count, 0)
        XCTAssertTrue(summary.known.isEmpty)
    }

    // MARK: - coverage: order and duplicates are preserved (count must equal types.count)

    // `known` is a `filter` over `types`, so it preserves input order AND duplicates: the documented
    // contract is that `count` always equals `types.count`, and the named list reads in advertised
    // order. Pin an all-known list with a repeat so a refactor to a Set (which would dedupe/reorder)
    // is caught.
    func testKnownPreservesInputOrderAndDuplicates() {
        let types = [
            PasteboardUTI.png,
            PasteboardUTI.utf8PlainText,
            PasteboardUTI.png,            // duplicate, must survive
            PasteboardUTI.rtf,
        ]
        let summary = CaptureCoordinator.loggableTypes(types)

        XCTAssertEqual(summary.count, 4, "count is always types.count, duplicates included")
        XCTAssertEqual(summary.known, types, "known preserves advertised order and keeps duplicates")
    }

    // With custom UTIs interleaved, the known list keeps the known UTIs in their original relative
    // order while the customs are dropped, and count still reflects every advertised type.
    func testKnownPreservesOrderWithCustomInterleaved() {
        let types = ["com.a.custom-one", PasteboardUTI.png, "com.b.custom-two", PasteboardUTI.tiff, "com.a.custom-one"]
        let summary = CaptureCoordinator.loggableTypes(types)

        XCTAssertEqual(summary.count, 5, "every advertised type counts, custom or not")
        XCTAssertEqual(summary.known, [PasteboardUTI.png, PasteboardUTI.tiff],
                       "only allowlisted UTIs are named, in advertised order")
    }

    // MARK: - coverage: the full allowlist passes, exactly

    // Every PasteboardUTI constant that seeds the allowlist passes through by name when advertised
    // alone. Guards against a constant being dropped from the allowlist set (which would silently
    // stop naming a well-known type). ocrText/rtf/html/url/fileURL were not individually pinned.
    func testEveryKnownUTIConstantPassesAllowlist() {
        let known = [
            PasteboardUTI.utf8PlainText, PasteboardUTI.rtf, PasteboardUTI.html,
            PasteboardUTI.png, PasteboardUTI.tiff, PasteboardUTI.fileURL, PasteboardUTI.url,
            PasteboardUTI.ocrText,
        ]
        for uti in known {
            let summary = CaptureCoordinator.loggableTypes([uti])
            XCTAssertEqual(summary.known, [uti], "\(uti) is a well-known UTI and must be nameable")
        }
    }

    // Every nspasteboard marker raw value (concealed/transient/autoGenerated/source) is allowlisted,
    // so a skip line naming the marker that caused the skip is fine -- the markers are convention
    // constants, not third-party payload. Iterating allCases catches a new marker added without an
    // allowlist entry.
    func testEveryPasteboardMarkerRawValuePassesAllowlist() {
        for marker in PasteboardMarker.allCases {
            let summary = CaptureCoordinator.loggableTypes([marker.rawValue])
            XCTAssertEqual(summary.known, [marker.rawValue], "\(marker.rawValue) is a convention marker and must be nameable")
        }
    }

    // MARK: - coverage: screenshot-synthesized / common image UTIs are nameable (fix-22)

    // CopyNest itself synthesizes these (ScreenshotWatcher.uti(forExtension:)), and real
    // pasteboards commonly advertise them for jpeg/heic/gif/generic-image clips. Pinned as literal
    // strings, not PasteboardUTI constants (none exist for these), so this test can't drift with a
    // constant's definition -- it independently re-states what ScreenshotWatcher spells.
    func testScreenshotSynthesizedImageUTIsPassAllowlist() {
        let imageUTIs = ["public.jpeg", "public.heic", "com.compuserve.gif", "public.image"]
        for uti in imageUTIs {
            let summary = CaptureCoordinator.loggableTypes([uti])
            XCTAssertEqual(summary.known, [uti], "\(uti) is a well-known image UTI and must be nameable")
        }
    }

    // MARK: - coverage: near-miss strings must NOT pass (exact-match contract)

    // The allowlist is exact-match: a superstring, a prefix, a case variant, or a whitespace-padded
    // form of a known UTI is NOT a known UTI. A near-miss that leaked through would let a crafted
    // custom string ride into the log by resembling a public type.
    func testNearMissStringsAreNeverNamed() {
        let nearMisses = [
            "public.utf8-plain-text2",           // superstring
            "public.pn",                          // prefix of public.png
            "PUBLIC.PNG",                         // case variant
            "public.png ",                        // trailing space
            " public.png",                        // leading space
            "org.nspasteboard.ConcealedTypeX",   // marker superstring
            "xpublic.png",                        // substring-embedding
        ]
        for miss in nearMisses {
            let summary = CaptureCoordinator.loggableTypes([miss])
            XCTAssertEqual(summary.count, 1, "the near-miss still counts toward the total")
            XCTAssertTrue(summary.known.isEmpty, "\(miss) is not an exact allowlist match and must never be named")
        }
    }

    // MARK: - coverage: no custom UTI substring ever survives into the loggable rendering

    // Sweep several third-party UTI shapes that embed identifying values (a token, a UUID, a
    // filesystem path). None may appear in `known`, and none of their sensitive substrings may
    // appear in any joined rendering of `known`. This is the leak-shaped invariant: the unified log
    // never learns a third-party UTI string.
    func testNoCustomUTISubstringSurvivesInKnown() {
        let customs = [
            "com.acme.secret-token-abcdef",
            "com.vault.550e8400-e29b-41d4",
            "com.finder./Users/bob/private",
        ]
        let types = [PasteboardUTI.png] + customs + [PasteboardUTI.tiff]
        let summary = CaptureCoordinator.loggableTypes(types)

        XCTAssertEqual(summary.count, 5)
        XCTAssertEqual(summary.known, [PasteboardUTI.png, PasteboardUTI.tiff], "only the two allowlisted UTIs")
        let rendered = summary.known.joined(separator: ",")
        for needle in ["secret", "token", "abcdef", "550e8400", "e29b", "bob", "private", "Users"] {
            XCTAssertFalse(rendered.contains(needle), "no third-party UTI substring (\(needle)) survives into the log rendering")
        }
    }
}
#endif
