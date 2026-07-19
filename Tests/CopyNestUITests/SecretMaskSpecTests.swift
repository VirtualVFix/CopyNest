// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import XCTest
@testable import CopyNestCore
@testable import CopyNestUI

/// feature-17 2026-07-05 revision: `secretMaskSpec` is now a pure function of `charCount` (the
/// stored column) and `fragments` (already derived by `SecretMaskPolicy.renderFragments`) --
/// nothing here decrypts or re-runs the guard. Real-size OFF always renders exactly
/// `SecretMaskDefaults.hiddenCount` (16) total, fragments included; real-size ON renders
/// `min(charCount, HistoryQuery.previewCharBudget)` (140) total, the SAME budget every text
/// preview is capped at (the old separate 28-glyph cap is gone).
final class SecretMaskSpecTests: XCTestCase {
    /// Runs a text through the REAL write -> render pipeline (`storedFragments` then
    /// `renderFragments`), so a test's fragments are exactly what the app would actually produce
    /// for that style/length, not a hand-picked stand-in.
    private func fragments(for text: String, style: SecretMaskStyle) -> MaskFragments? {
        let stored = SecretMaskPolicy.storedFragments(text: text, style: style)
        return SecretMaskPolicy.renderFragments(style: style, head: stored?.head, tail: stored?.tail, charCount: text.count)
    }

    private static let sample16 = "1234567890123456" // a worked example at the n>=16 threshold

    // MARK: - Real-size OFF: total is always exactly 16, per style

    func testRealSizeOffHideAllIsSixteenBullets() {
        let spec = secretMaskSpec(realSize: false, charCount: nil, fragments: nil)
        XCTAssertEqual(spec, MaskSpec(bulletCount: 16, head: nil, tail: nil))
    }

    func testRealSizeOffShowTailIsThirteenBulletsPlusThreeChars() {
        let spec = secretMaskSpec(realSize: false, charCount: nil, fragments: fragments(for: Self.sample16, style: .showTail))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 13, head: nil, tail: "456"))
    }

    func testRealSizeOffShowHeadIsFourCharsPlusTwelveBullets() {
        let spec = secretMaskSpec(realSize: false, charCount: nil, fragments: fragments(for: Self.sample16, style: .showHead))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 12, head: "1234", tail: nil))
    }

    func testRealSizeOffShowEndsIsFourPlusEightBulletsPlusFour() {
        let spec = secretMaskSpec(realSize: false, charCount: nil, fragments: fragments(for: Self.sample16, style: .showEnds))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 8, head: "1234", tail: "3456"))
    }

    // MARK: - Real-size ON: total = min(charCount, previewCharBudget), bullets = total - visible

    func testRealSizeOnCountSixRendersSixBullets() {
        let spec = secretMaskSpec(realSize: true, charCount: 6, fragments: nil)
        XCTAssertEqual(spec, MaskSpec(bulletCount: 6, head: nil, tail: nil))
    }

    func testRealSizeOnCountThreeRendersThreeBullets() {
        let spec = secretMaskSpec(realSize: true, charCount: 3, fragments: nil)
        XCTAssertEqual(spec, MaskSpec(bulletCount: 3, head: nil, tail: nil))
    }

    // The R6.4 cap removal: the old 28-glyph ceiling is gone. A charCount of 200 (no fragments)
    // renders exactly HistoryQuery.previewCharBudget (140) bullets, not 28 -- the SAME bound the
    // row/detail text preview already uses, so a long secret's glyph run truncates the same way
    // any long text row does (native lineLimit + truncationMode(.tail), never an appended "…").
    func testRealSizeOnCapsAtPreviewCharBudgetNotTwentyEight() {
        let spec = secretMaskSpec(realSize: true, charCount: 200, fragments: nil)
        XCTAssertEqual(spec.bulletCount, HistoryQuery.previewCharBudget, "the cap is 140, not the old 28")
        XCTAssertEqual(HistoryQuery.previewCharBudget, 140, "sanity: no separate constant was introduced")
    }

    func testRealSizeOnWithEndsCapsTotalAtPreviewCharBudgetThenSubtractsVisible() {
        let long = String(repeating: "a", count: 200)
        let spec = secretMaskSpec(realSize: true, charCount: 200, fragments: fragments(for: long, style: .showEnds))
        // total = min(200, 140) = 140; visible = 8 (head 4 + tail 4); bullets = 140 - 8 = 132.
        XCTAssertEqual(spec.bulletCount, 132)
        XCTAssertEqual(spec.head?.count, 4)
        XCTAssertEqual(spec.tail?.count, 4)
    }

    func testRealSizeOnWithTailUnderTheCapUsesCharCountDirectly() {
        let spec = secretMaskSpec(realSize: true, charCount: 16, fragments: fragments(for: Self.sample16, style: .showTail))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 13, head: nil, tail: "456"),
                       "total = min(16, 140) = 16, bullets = 16 - 3 = 13")
    }

    // MARK: - NULL semantics: nil or <= 0 char count falls back to the default 16 even with real-size on

    func testRealSizeOnNilCountFallsBackToDefaultSixteen() {
        let spec = secretMaskSpec(realSize: true, charCount: nil, fragments: nil)
        XCTAssertEqual(spec, MaskSpec(bulletCount: 16, head: nil, tail: nil))
    }

    func testRealSizeOnZeroCountFallsBackToDefaultSixteen() {
        let spec = secretMaskSpec(realSize: true, charCount: 0, fragments: nil)
        XCTAssertEqual(spec.bulletCount, 16)
    }

    func testRealSizeOnNegativeCountFallsBackToDefaultSixteen() {
        let spec = secretMaskSpec(realSize: true, charCount: -5, fragments: nil)
        XCTAssertEqual(spec.bulletCount, 16)
    }

    // MARK: - Short-secret guard fallback: a failed guard still renders correctly on both axes

    func testShortSecretGuardFallbackRealSizeOffRendersSixteenNoFragment() {
        // n=6 fails the tail guard (n-v=3 < 4): storedFragments already returns nil.
        let spec = secretMaskSpec(realSize: false, charCount: nil, fragments: fragments(for: "123456", style: .showTail))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 16, head: nil, tail: nil),
                       "a failed guard renders hide-all, never a partial fragment")
    }

    func testShortSecretGuardFallbackRealSizeOnRendersRealCountAsPlainBullets() {
        let spec = secretMaskSpec(realSize: true, charCount: 6, fragments: fragments(for: "123456", style: .showTail))
        XCTAssertEqual(spec, MaskSpec(bulletCount: 6, head: nil, tail: nil))
    }

    // MARK: - Total rendered length invariant across every style x real-size combo

    func testTotalRenderedLengthInvariantForEveryStyleAndRealSize() {
        for style in SecretMaskStyle.allCases {
            for n in 1...40 {
                let text = String(repeating: "a", count: n)
                let frags = fragments(for: text, style: style)

                let off = secretMaskSpec(realSize: false, charCount: n, fragments: frags)
                let offRendered = off.bulletCount + (off.head?.count ?? 0) + (off.tail?.count ?? 0)
                XCTAssertEqual(offRendered, 16,
                               "\(style) n=\(n) real-size OFF must render exactly 16 glyphs")

                let on = secretMaskSpec(realSize: true, charCount: n, fragments: frags)
                let onRendered = on.bulletCount + (on.head?.count ?? 0) + (on.tail?.count ?? 0)
                XCTAssertEqual(onRendered, min(n, HistoryQuery.previewCharBudget),
                               "\(style) n=\(n) real-size ON must render exactly min(n, 140) glyphs")
            }
        }
    }

    // MARK: - Never renders the whole secret

    func testSpecNeverExposesTheFullSecretLength() {
        for style in [SecretMaskStyle.showTail, .showHead, .showEnds] {
            for length in 1...30 {
                let text = String(repeating: "a", count: length)
                for realSize in [false, true] {
                    let spec = secretMaskSpec(realSize: realSize, charCount: length, fragments: fragments(for: text, style: style))
                    let visible = (spec.head?.count ?? 0) + (spec.tail?.count ?? 0)
                    XCTAssertLessThan(visible, length,
                                      "\(style) len=\(length) realSize=\(realSize) must not expose the full secret")
                }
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

    // MARK: - R6.7: secretCharCountLine gating

    func testSecretCharCountLineHiddenWhenRealSizeOff() {
        XCTAssertNil(secretCharCountLine(charCount: 42, realSize: false))
    }

    func testSecretCharCountLineHiddenWhenCharCountNil() {
        XCTAssertNil(secretCharCountLine(charCount: nil, realSize: true))
    }

    func testSecretCharCountLineShowsCountWhenBothConditionsHold() {
        XCTAssertEqual(secretCharCountLine(charCount: 42, realSize: true), "42 characters")
    }

    func testSecretCharCountLineSingularForOneCharacter() {
        XCTAssertEqual(secretCharCountLine(charCount: 1, realSize: true), "1 character")
    }
}
#endif
