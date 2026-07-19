// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// feature-17 2026-07-05 revision: fragments as stored metadata. `storedFragments` is the
/// CAPTURE-time write policy (what `mask_head`/`mask_tail` hold on disk); `renderFragments` is
/// the DISPLAY-time derive (what a style shows from those stored columns). Both are pure and
/// decrypt-free. Widths are the user's exact examples (tail 3, head 4, ends 4+4); the combined
/// guard -- `n - v >= 4 AND v <= n / 2` (integer division) on the total visible width `v` --
/// never leaves fewer than 4 characters masked or shows more than half the secret.
final class SecretMaskPolicyTests: XCTestCase {
    // MARK: - storedFragments: hideAll never writes anything, whatever the length

    func testHideAllStoredFragmentsIsAlwaysNil() {
        for length in [0, 1, 4, 16, 100] {
            let text = String(repeating: "x", count: length)
            XCTAssertNil(SecretMaskPolicy.storedFragments(text: text, style: .hideAll),
                         "hideAll must never write a stored fragment, length \(length)")
        }
    }

    // MARK: - storedFragments: the write table per style at n = 6, 7, 8, 15, 16

    // n < 7: no style stores anything (below every guard threshold).
    func testStoredFragmentsBelowSevenWritesNothingForAnyPartialStyle() {
        let text = String(repeating: "a", count: 6)
        for style in [SecretMaskStyle.showHead, .showTail, .showEnds] {
            XCTAssertNil(SecretMaskPolicy.storedFragments(text: text, style: style),
                         "\(style) at n=6 must write nothing")
        }
    }

    // n == 7: only showTail writes (tail3); showHead/showEnds still write nothing.
    func testStoredFragmentsAtSevenOnlyShowTailWrites() {
        let text = "1234567"
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showTail),
                       MaskFragments(head: nil, tail: "567"))
        XCTAssertNil(SecretMaskPolicy.storedFragments(text: text, style: .showHead))
        XCTAssertNil(SecretMaskPolicy.storedFragments(text: text, style: .showEnds))
    }

    // n == 8: showHead now writes (head4); showTail still writes its narrow tail3 (not the wider
    // superset, since the superset itself fails the guard below 16); showEnds still nothing.
    func testStoredFragmentsAtEightNarrowsToActiveStyleOwnWidth() {
        let text = "12345678"
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showHead),
                       MaskFragments(head: "1234", tail: nil))
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showTail),
                       MaskFragments(head: nil, tail: "678"))
        XCTAssertNil(SecretMaskPolicy.storedFragments(text: text, style: .showEnds),
                     "showEnds needs n>=16; n=8 still writes nothing")
    }

    // n == 15: same narrow band as n=8 (the superset still fails: v=8, n/2=7, 8<=7 is false).
    func testStoredFragmentsAtFifteenStillNarrowsPerStyle() {
        let text = String(repeating: "a", count: 15)
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showHead)?.head?.count, 4)
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showTail)?.tail?.count, 3)
        XCTAssertNil(SecretMaskPolicy.storedFragments(text: text, style: .showEnds))
    }

    // n == 16: the superset (head4 + tail4) passes the combined guard (v=8, n/2=8), so EVERY
    // partial style stores the SAME wide pair -- serving a later style switch with no backfill.
    func testStoredFragmentsAtSixteenStoresTheSupersetForEveryStyle() {
        let text = "1234567890123456"
        let expected = MaskFragments(head: "1234", tail: "3456")
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showHead), expected)
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showTail), expected,
                       "showTail still stores the WIDE tail4 at n>=16, not just its rendered tail3")
        XCTAssertEqual(SecretMaskPolicy.storedFragments(text: text, style: .showEnds), expected)
    }

    // MARK: - The combined-guard invariant: a stored pair never leaves < 4 masked or shows > half

    func testStoredFragmentsCombinedGuardNeverLeavesFewerThanFourMaskedOrShowsMoreThanHalf() {
        for style in [SecretMaskStyle.showHead, .showTail, .showEnds] {
            for n in 0...40 {
                let text = String(repeating: "a", count: n)
                guard let fragments = SecretMaskPolicy.storedFragments(text: text, style: style) else { continue }
                let visible = (fragments.head?.count ?? 0) + (fragments.tail?.count ?? 0)
                XCTAssertGreaterThanOrEqual(n - visible, 4, "\(style) n=\(n) leaves fewer than 4 masked")
                XCTAssertLessThanOrEqual(visible, n / 2, "\(style) n=\(n) shows more than half")
            }
        }
    }

    // MARK: - renderFragments: derive table

    func testRenderFragmentsHideAllIsAlwaysNil() {
        XCTAssertNil(SecretMaskPolicy.renderFragments(style: .hideAll, head: "1234", tail: "3456", charCount: 16))
    }

    func testRenderFragmentsNilCharCountIsNil() {
        XCTAssertNil(SecretMaskPolicy.renderFragments(style: .showHead, head: "1234", tail: nil, charCount: nil))
    }

    func testRenderFragmentsMissingSideIsNil() {
        XCTAssertNil(SecretMaskPolicy.renderFragments(style: .showHead, head: nil, tail: "3456", charCount: 16),
                     "showHead with no stored head renders nothing")
        XCTAssertNil(SecretMaskPolicy.renderFragments(style: .showTail, head: "1234", tail: nil, charCount: 16),
                     "showTail with no stored tail renders nothing")
        XCTAssertNil(SecretMaskPolicy.renderFragments(style: .showEnds, head: "1234", tail: nil, charCount: 16),
                     "showEnds needs BOTH sides present")
    }

    func testRenderFragmentsEmptyStringTreatedAsNil() {
        XCTAssertNil(SecretMaskPolicy.renderFragments(style: .showHead, head: "", tail: nil, charCount: 16),
                     "an empty string must be treated exactly like nil, never written in the first place")
    }

    // showTail slices the LAST 3 characters of a stored tail4 -- the superset's tail serves the
    // narrower style without a second stored width.
    func testRenderFragmentsShowTailSlicesLastThreeOfStoredTailFour() {
        let fragments = SecretMaskPolicy.renderFragments(style: .showTail, head: "1234", tail: "3456", charCount: 16)
        XCTAssertEqual(fragments, MaskFragments(head: nil, tail: "456"))
    }

    func testRenderFragmentsShowHeadUsesStoredHeadVerbatim() {
        let fragments = SecretMaskPolicy.renderFragments(style: .showHead, head: "1234", tail: "3456", charCount: 16)
        XCTAssertEqual(fragments, MaskFragments(head: "1234", tail: nil))
    }

    func testRenderFragmentsShowEndsUsesBothStoredSidesVerbatim() {
        let fragments = SecretMaskPolicy.renderFragments(style: .showEnds, head: "1234", tail: "3456", charCount: 16)
        XCTAssertEqual(fragments, MaskFragments(head: "1234", tail: "3456"))
    }

    // Defensive re-check: a legacy/tampered row with n=8 storing head4 renders fine for showHead,
    // but showEnds (its own guard needs n>=16) must refuse even if both columns happen to be set.
    func testRenderFragmentsReChecksTheGuardAgainstCharCountDefensively() {
        XCTAssertNotNil(SecretMaskPolicy.renderFragments(style: .showHead, head: "1234", tail: nil, charCount: 8))
        XCTAssertNil(SecretMaskPolicy.renderFragments(style: .showEnds, head: "1234", tail: "3456", charCount: 8),
                     "a tampered/legacy row with n=8 must not render ends: the guard is re-checked, not trusted")
    }

    // MARK: - purgesStoredFragments

    func testPurgesStoredFragmentsOnlyTruePartialToHideAll() {
        XCTAssertTrue(SecretMaskPolicy.purgesStoredFragments(old: .showTail, new: .hideAll))
        XCTAssertTrue(SecretMaskPolicy.purgesStoredFragments(old: .showHead, new: .hideAll))
        XCTAssertTrue(SecretMaskPolicy.purgesStoredFragments(old: .showEnds, new: .hideAll))
        XCTAssertFalse(SecretMaskPolicy.purgesStoredFragments(old: .hideAll, new: .hideAll))
        XCTAssertFalse(SecretMaskPolicy.purgesStoredFragments(old: .hideAll, new: .showTail),
                       "hideAll -> partial changes nothing at rest")
        XCTAssertFalse(SecretMaskPolicy.purgesStoredFragments(old: .showTail, new: .showHead),
                       "partial-to-partial never purges: render just derives the new style's slice")
    }

    // MARK: - Grapheme-cluster slicing (head4/tail4 must never split a cluster)

    // SECURITY: the write policy slices with `String.prefix/suffix`, and the guard counts with
    // `text.count` -- both are grapheme-cluster (Character) operations, and `char_count` at capture
    // is the SAME `String.count` (CaptureCoordinatorTests.testCharCountCountsGraphemeClustersNotBytes).
    // A scalar- or byte-based slice would split a ZWJ family or a combining pair, leaking a partial
    // cluster and disagreeing with the count the guard/render math trusts. These pin that head4/tail4
    // are always whole clusters, consistent with the count, for multi-scalar secrets.

    func testStoredFragmentsSlicesWholeGraphemeClustersNotScalars() {
        // A 16-cluster secret whose FIRST cluster is a 7-scalar ZWJ family and LAST is a 2-scalar
        // regional-indicator flag, so a boundary-blind slice would visibly corrupt an end.
        let family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}\u{1F466}" // 👨‍👩‍👧‍👦, one cluster
        let accentedE = "e\u{0301}"                                               // é, one cluster (2 scalars)
        let flag = "\u{1F1FA}\u{1F1F8}"                                            // 🇺🇸, one cluster (2 scalars)
        let text = family + String(repeating: accentedE, count: 14) + flag
        XCTAssertEqual(text.count, 16, "sanity: exactly 16 grapheme clusters")

        let stored = SecretMaskPolicy.storedFragments(text: text, style: .showEnds)
        let head = try? XCTUnwrap(stored?.head)
        let tail = try? XCTUnwrap(stored?.tail)

        // 4 WHOLE clusters per side, byte-identical to the grapheme-aware prefix/suffix.
        XCTAssertEqual(head?.count, 4, "head is 4 grapheme clusters, matching the count the guard used")
        XCTAssertEqual(tail?.count, 4)
        XCTAssertEqual(head, String(text.prefix(4)))
        XCTAssertEqual(tail, String(text.suffix(4)))
        // The killer check: a scalar-based slice of "4" would be exactly 4 scalars; a grapheme-based
        // slice of these multi-scalar clusters is strictly MORE scalars than clusters.
        XCTAssertGreaterThan(head?.unicodeScalars.count ?? 0, 4,
                             "the head kept whole multi-scalar clusters, not 4 raw scalars")
        XCTAssertEqual(head?.first, Character(family), "the head begins with the intact ZWJ family, not a fragment of it")
        XCTAssertEqual(tail?.last, Character(flag), "the tail ends with the intact flag, not a lone regional indicator")
        // The emoji secret satisfies the SAME combined guard as an ASCII one: grapheme counting is
        // internally consistent between the slice widths and `text.count`.
        let visible = (head?.count ?? 0) + (tail?.count ?? 0)
        XCTAssertGreaterThanOrEqual(text.count - visible, 4)
        XCTAssertLessThanOrEqual(visible, text.count / 2)
    }

    func testStoredFragmentsCombiningMarkHeadStaysWhole() {
        let accentedE = "e\u{0301}" // é as base + combining acute, one 2-scalar cluster
        let text = String(repeating: accentedE, count: 16)
        XCTAssertEqual(text.count, 16)

        let head = SecretMaskPolicy.storedFragments(text: text, style: .showHead)?.head
        XCTAssertEqual(head?.count, 4, "4 whole combining clusters")
        XCTAssertEqual(head?.unicodeScalars.count, 8, "4 clusters x 2 scalars: no dangling combining mark")
        XCTAssertEqual(head, String(repeating: accentedE, count: 4))
    }

    func testRenderFragmentsShowTailSlicesWholeGraphemesFromStoredTail() {
        // A stored tail of 4 emoji clusters; showTail renders its last 3, which must be 3 WHOLE
        // clusters (tail3 is a grapheme suffix of tail4), never a scalar cut inside one.
        let storedTail = "\u{1F600}\u{1F601}\u{1F602}\u{1F603}" // 😀😁😂😃, 4 clusters
        let rendered = SecretMaskPolicy.renderFragments(style: .showTail, head: "\u{1F60A}\u{1F60B}\u{1F60C}\u{1F60D}",
                                                        tail: storedTail, charCount: 16)?.tail
        XCTAssertEqual(rendered?.count, 3, "the rendered tail is 3 whole clusters")
        XCTAssertEqual(rendered, String(storedTail.suffix(3)), "last 3 clusters of the stored tail, boundary-aligned")
        XCTAssertGreaterThan(rendered?.unicodeScalars.count ?? 0, 0)
        XCTAssertFalse(rendered?.contains("\u{1F600}") ?? true, "the dropped first cluster is not partially present")
    }

    // MARK: - F2a (fix-25): applyStyleChange sequences the coordinator update before any purge
    //
    // AppDelegate used to fire `coordinator.updateSettings` and the style-change purge as two
    // INDEPENDENT fire-and-forget Tasks, so a copy processed between the settings write and
    // updateSettings actually landing could store fragments under the OLD style AFTER the purge
    // ran (the purge and the stale insert could interleave in either order). `applyStyleChange`
    // is the pure, testable orchestration AppDelegate now delegates to: it awaits the coordinator
    // update to completion BEFORE ever attempting a purge, so the two can never race. Spy
    // closures stand in for the real coordinator/store; no ClipStore/CaptureCoordinator/
    // AppDelegate is needed to prove the order.

    func testApplyStyleChangeUpdatesCoordinatorBeforePurgingWhenStyleCrossesToHideAll() async {
        let recorder = CallOrderRecorder()
        let outcome = await SecretMaskPolicy.applyStyleChange(
            old: .showHead, new: .hideAll,
            updateCoordinator: { recorder.note("coordinator") },
            clearStoredFragments: { recorder.note("purge") }
        )
        XCTAssertEqual(outcome, .purged)
        XCTAssertEqual(recorder.order, ["coordinator", "purge"],
                       "F2a: the coordinator must see the new style before any purge can run, never the reverse")
    }

    func testApplyStyleChangeSkipsPurgeForNonQualifyingTransition() async {
        let recorder = CallOrderRecorder()
        let outcome = await SecretMaskPolicy.applyStyleChange(
            old: .showHead, new: .showTail,   // partial-to-partial: purgesStoredFragments is false
            updateCoordinator: { recorder.note("coordinator") },
            clearStoredFragments: { recorder.note("purge") }
        )
        XCTAssertEqual(outcome, .notApplicable)
        XCTAssertEqual(recorder.order, ["coordinator"],
                       "the coordinator update is unconditional on every settings change, but a partial-to-partial switch must never purge")
    }

    // F4: a purge failure must be reported distinctly, not silently swallowed as a success.
    func testApplyStyleChangeReportsPurgeFailureDistinctly() async {
        struct PurgeError: Error {}
        let outcome = await SecretMaskPolicy.applyStyleChange(
            old: .showEnds, new: .hideAll,
            updateCoordinator: {},
            clearStoredFragments: { throw PurgeError() }
        )
        XCTAssertEqual(outcome, .purgeFailed,
                       "a thrown purge must report .purgeFailed, distinguishable from .purged")
    }
}

/// Thread-safe call-order spy for `applyStyleChange`'s `@Sendable` closures: this test class
/// isn't actor-isolated, so a plain captured `var` fails the Sendable check. Mirrors the
/// lock-based `RecordingAppLog` pattern used elsewhere in the suite.
private final class CallOrderRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var _order: [String] = []

    func note(_ label: String) {
        lock.lock(); defer { lock.unlock() }
        _order.append(label)
    }

    var order: [String] {
        lock.lock(); defer { lock.unlock() }
        return _order
    }
}
