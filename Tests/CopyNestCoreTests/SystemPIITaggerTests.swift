// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// The ONLY suite that runs the real OS models (NLTagger + NSDataDetector) behind
/// `SystemPIITagger`. Like `ScreenRecordingDetectorTests` exercises the live edge on
/// clear-cut data, these assert only unambiguous `.contains` membership (never
/// set-equality), so an OS model update that shifts a borderline tag can't break CI.
/// The stage ordering / rule / category logic is covered headlessly in
/// `ClassifierPIITests`.
final class SystemPIITaggerTests: XCTestCase {
    private let tagger = SystemPIITagger()

    func testRealTaggerDetectsPersonName() {
        // Unambiguous EN given+family name in an English sentence (NLTagger NER is
        // EN-gated in v1, so the surrounding prose keeps the dominant language English).
        let labels = tagger.labels(in: "Please email John Smith about the report.")
        XCTAssertTrue(labels.contains(.personName), "an unambiguous EN person name yields .personName")
    }

    func testRealTaggerDetectsPhoneNumber() {
        let labels = tagger.labels(in: "Call me at 555-867-5309 after lunch.")
        XCTAssertTrue(labels.contains(.phoneNumber), "NSDataDetector tags a US phone number")
    }

    func testRealTaggerDetectsPostalAddress() {
        let labels = tagger.labels(in: "Ship it to 1 Infinite Loop, Cupertino, CA 95014.")
        XCTAssertTrue(labels.contains(.postalAddress), "NSDataDetector tags a full US postal address")
    }

    func testRealTaggerIgnoresPlainProse() {
        // The negative, pitched drift-tolerant like the rest of this suite: assert the
        // hard, deterministic guarantees (NSDataDetector finds no phone or address in
        // ordinary prose) rather than full set-emptiness, which would risk flaking if a
        // future NLTagger NER model tagged a capitalized token as a name.
        let labels = tagger.labels(in: "the meeting is at 3pm to review the fix")
        XCTAssertFalse(labels.contains(.postalAddress), "no address in plain prose")
        XCTAssertFalse(labels.contains(.phoneNumber), "no phone number in plain prose")
        XCTAssertFalse(labels.contains(.personName), "no person name in this lowercase prose")
    }

    func testRealTaggerNeverEmitsEmail() {
        // FormatMatcher owns .email upstream; the tagger requests only phone+address
        // (and EN names), so an email-bearing string must never re-introduce .email here.
        let labels = tagger.labels(in: "reach me at user@example.com anytime")
        XCTAssertFalse(labels.contains(.email), "the PII tagger never emits .email (FormatMatcher owns it)")
    }
}
