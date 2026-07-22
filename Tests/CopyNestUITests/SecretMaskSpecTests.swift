// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
@testable import CopyNestCore
@testable import CopyNestUI

/// fix-25: `secretMaskSpec` is now a pure function of `fragments` (already derived by
/// `SecretMaskPolicy.renderFragments`) only -- nothing here decrypts, re-runs the guard, or
/// reads `charCount` (kept as a parameter for call-site compatibility, but ignored). The
/// rendered total is ALWAYS exactly `SecretMaskDefaults.hiddenCount` (16), fragments included,
/// on every surface -- the real-size disclosure option is gone entirely.
final class SecretMaskSpecTests: XCTestCase {
    /// Runs a text through the REAL write -> render pipeline (`storedFragments` then
    /// `renderFragments`), so a test's fragments are exactly what the app would actually produce
    /// for that style/length, not a hand-picked stand-in.
    private func fragments(for text: String, style: SecretMaskStyle) -> MaskFragments? {
        let stored = SecretMaskPolicy.storedFragments(text: text, style: style)
        return SecretMaskPolicy.renderFragments(style: style, head: stored?.head, tail: stored?.tail, charCount: text.count)
    }

    private static let sample16 = "1234567890123456" // a worked example at the n>=16 threshold

    // MARK: - Total is always exactly 16, per style

    func testHideAllIsSixteenBullets() {
        let spec = secretMaskSpec(charCount: nil, fragments: nil)
        XCTAssertEqual(spec, MaskSpec(bulletCount: 16, head: nil, tail: nil))
    }

    func testShowTailIsThirteenBulletsPlusThreeChars() {
        let spec = secretMaskSpec(charCount: nil, fragments: fragments(for: Self.sample16, style: .showTail))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 13, head: nil, tail: "456"))
    }

    func testShowHeadIsFourCharsPlusTwelveBullets() {
        let spec = secretMaskSpec(charCount: nil, fragments: fragments(for: Self.sample16, style: .showHead))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 12, head: "1234", tail: nil))
    }

    func testShowEndsIsFourPlusEightBulletsPlusFour() {
        let spec = secretMaskSpec(charCount: nil, fragments: fragments(for: Self.sample16, style: .showEnds))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 8, head: "1234", tail: "3456"))
    }

    // MARK: - Short-secret guard fallback: a failed guard still renders the constant 16

    func testShortSecretGuardFallbackRendersSixteenNoFragment() {
        // n=6 fails the tail guard (n-v=3 < 4): storedFragments already returns nil.
        let spec = secretMaskSpec(charCount: nil, fragments: fragments(for: "123456", style: .showTail))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 16, head: nil, tail: nil),
                       "a failed guard renders hide-all, never a partial fragment")
    }

    // MARK: - Total rendered length invariant across every style, independent of charCount

    func testTotalRenderedLengthInvariantForEveryStyle() {
        for style in SecretMaskStyle.allCases {
            for n in 1...40 {
                let text = String(repeating: "a", count: n)
                let frags = fragments(for: text, style: style)

                let spec = secretMaskSpec(charCount: n, fragments: frags)
                let rendered = spec.bulletCount + (spec.head?.count ?? 0) + (spec.tail?.count ?? 0)
                XCTAssertEqual(rendered, 16,
                               "\(style) n=\(n) must render exactly 16 glyphs, independent of charCount")
            }
        }
    }

    // MARK: - Never renders the whole secret

    func testSpecNeverExposesTheFullSecretLength() {
        for style in [SecretMaskStyle.showTail, .showHead, .showEnds] {
            for length in 1...30 {
                let text = String(repeating: "a", count: length)
                let spec = secretMaskSpec(charCount: length, fragments: fragments(for: text, style: style))
                let visible = (spec.head?.count ?? 0) + (spec.tail?.count ?? 0)
                XCTAssertLessThan(visible, length,
                                  "\(style) len=\(length) must not expose the full secret")
            }
        }
    }

    // MARK: - R6.6: the recording branch renders the CONSTANT 16, dropping the old preview-length clamp

    func testRecordingBranchRendersConstantSixteenRegardlessOfPreviewLength() {
        func row(preview: String) -> HistoryRow {
            HistoryRow(id: UUID(), primaryType: .text, sourceBundleID: nil, sourceAppName: nil,
                       capturedAt: Date(), expiresAt: nil, pinned: false, redacted: false,
                       byteSize: 0, preview: preview, labels: [])
        }
        XCTAssertEqual(maskedDisplay(for: row(preview: String(repeating: "a", count: 100)), isMasked: true),
                       .masked(count: 16), "a long preview must not raise the recording bullet count")
        XCTAssertEqual(maskedDisplay(for: row(preview: "ab"), isMasked: true), .masked(count: 16))
        XCTAssertEqual(maskedDisplay(for: row(preview: ""), isMasked: true), .masked(count: 16))
    }

    // MARK: - fix-25: a masked row's rendered length is ALWAYS the constant total, never the count
    //
    // The post-removal contract: a secret's real length is metadata the app may store, but no
    // surface may render it. `maskedDisplay` (the panel/strip shim) must therefore render exactly
    // `SecretMaskDefaults.hiddenCount` (16) glyphs total -- `16 - visibleFragmentWidth` bullets --
    // for a credential row, independent of `row.charCount`, for every fragment shape.
    //
    // Durability: the pin below never took a `realSize` argument, so it COMPILED and stayed
    // GREEN both before and after the removal -- it is the surviving guardrail. It was
    // legitimately already-green: the disclosure was opt-in and off by default, so the default
    // path already satisfied the invariant.

    /// A `.credential`-typed row carrying just a `char_count`, the masked shape `maskedDisplay`
    /// routes through its credential branch.
    private func credRow(charCount: Int?) -> HistoryRow {
        HistoryRow(
            id: UUID(), primaryType: .credential, sourceBundleID: nil, sourceAppName: nil,
            capturedAt: Date(), expiresAt: nil, pinned: false, redacted: false,
            byteSize: 0, preview: "", labels: [], charCount: charCount
        )
    }

    // DURABLE (green today AND after fix-25): the masked spec a credential row renders is
    // byte-identical for charCount 6, 42, and nil, and always totals 16 glyphs, for every fragment
    // shape. Fragments are held CONSTANT (pre-derived) so this isolates the length-disclosure
    // question from `renderFragments`' own charCount-gated short-secret guard.
    func testFix25MaskSpecConstantSixteenIndependentOfCharCount() {
        let fragmentShapes: [(head: String?, tail: String?)] = [
            (nil, nil), (nil, "456"), ("1234", nil), ("1234", "3456")
        ]
        for shape in fragmentShapes {
            let fixed = MaskFragments(head: shape.head, tail: shape.tail)
            let visible = (shape.head?.count ?? 0) + (shape.tail?.count ?? 0)
            let expected = RowDisplayText.masked(
                MaskSpec(bulletCount: 16 - visible, head: shape.head, tail: shape.tail))

            let specs: [RowDisplayText] = [6, 42, nil].map { cc in
                maskedDisplay(for: credRow(charCount: cc), isMasked: false, fragments: fixed)
            }
            XCTAssertEqual(specs[0], specs[1], "charCount 6 vs 42 must render the same masked spec (\(shape))")
            XCTAssertEqual(specs[1], specs[2], "charCount 42 vs nil must render the same masked spec (\(shape))")
            XCTAssertEqual(specs[0], expected, "the total must be the constant 16, never the char count (\(shape))")
        }
    }

    // MARK: - fix-25: the DETAIL shim's masked body is the same constant-16 total, every style
    //
    // `maskedDisplay` (above) is the list/strip/popover shim; `detailDisplay` is the separate
    // detail-pane/peek shim. Its `.masked` branch now passes `charCount: nil` unconditionally
    // (ItemDetail carries no count, and fix-25 deleted the `realCount` parameter), so the pane can
    // structurally never render a length. This walks every style through the REAL fragment
    // pipeline and pins: constant 16-glyph total, fragments verbatim from the stored columns, and
    // byte-identity with the row shim's own `secretMaskSpec(charCount: nil, ...)`.

    /// A `.masked`-body detail (the Core gate fired before decrypt, so there is no content here).
    private func maskedDetail() -> ItemDetail {
        ItemDetail(
            id: UUID(), body: .masked, formats: [], sourceAppName: nil, sourceBundleID: nil,
            capturedAt: Date(), expiresAt: nil, byteSize: 0
        )
    }

    func testFix25DetailDisplayMaskedBodyConstantAcrossEveryStyleAndFragmentShape() {
        let detail = maskedDetail()
        for style in SecretMaskStyle.allCases {
            let frags = fragments(for: Self.sample16, style: style)
            guard case .masked(let spec) = detailDisplay(for: detail, isMasked: false, fragments: frags) else {
                return XCTFail("a masked detail body must render masked, not text/image (\(style))")
            }
            let rendered = spec.bulletCount + (spec.head?.count ?? 0) + (spec.tail?.count ?? 0)
            XCTAssertEqual(rendered, 16, "\(style): the detail total must be the constant 16")
            XCTAssertEqual(spec.head, frags?.head, "\(style): head must be the stored fragment verbatim")
            XCTAssertEqual(spec.tail, frags?.tail, "\(style): tail must be the stored fragment verbatim")
            XCTAssertEqual(spec, secretMaskSpec(charCount: nil, fragments: frags),
                           "\(style): the detail shim must be byte-identical to the nil-charCount row spec")
        }
    }

    // A long secret proves the nil-charCount path directly: showEnds on a 40-char secret exposes
    // 4+4 fragment glyphs, so the total is the constant 16 (8 bullets), NEVER the secret's 40.
    func testFix25DetailDisplayMaskedBodyIgnoresTheSecretsRealLength() {
        let long = String(repeating: "a", count: 40)
        let frags = fragments(for: long, style: .showEnds)
        guard case .masked(let spec) = detailDisplay(for: maskedDetail(), isMasked: false, fragments: frags) else {
            return XCTFail("a masked detail body must render masked")
        }
        XCTAssertEqual(spec, MaskSpec(bulletCount: 8, head: "aaaa", tail: "aaaa"),
                       "total = constant 16 (8 bullets + 4 head + 4 tail), independent of the real length 40")
    }
}
#endif
