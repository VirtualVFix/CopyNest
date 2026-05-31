// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

final class ClassifierTests: XCTestCase {
    let classifier = Classifier()

    func testConcealedMarkerDrops() {
        let outcome = classifier.classify(text: "secret", types: [PasteboardMarker.concealed.rawValue])
        XCTAssertEqual(outcome.rule, .drop)
    }

    func testTransientMarkerDrops() {
        let outcome = classifier.classify(text: nil, types: [PasteboardMarker.transient.rawValue])
        XCTAssertEqual(outcome.rule, .drop)
    }

    func testGithubPATIsCredentialShape() {
        let pat = "ghp_" + String(repeating: "A", count: 40)
        let outcome = classifier.classify(text: pat, types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .shortTTL)
        XCTAssertTrue(outcome.labels.contains(.githubPAT))
    }

    func testJWTIsCredentialShape() {
        let jwt = "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTY3ODkwIn0.SflKxwRJSMeKKF2QT4fwpMeJf36POk6yJV_adQssw5c"
        let outcome = classifier.classify(text: jwt, types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .shortTTL)
        XCTAssertTrue(outcome.labels.contains(.jwt))
    }

    func testAWSKey() {
        let key = "AKIAIOSFODNN7EXAMPLE"
        let outcome = classifier.classify(text: key, types: [PasteboardUTI.utf8PlainText])
        XCTAssertTrue(outcome.labels.contains(.awsKey))
        XCTAssertEqual(outcome.rule, .shortTTL)
    }

    func testHighEntropyToken() {
        let token = "x9F2vBq7Z3pLs6Wm4Yt8H1eK0NjQ"
        let outcome = classifier.classify(text: token, types: [PasteboardUTI.utf8PlainText])
        XCTAssertTrue(outcome.labels.contains(.highEntropySecret))
    }

    func testLuhnValidCreditCardDetected() {
        let card = "4111 1111 1111 1111"
        XCTAssertTrue(FormatMatcher.containsLuhnValidCardNumber(card))
    }

    func testEmailIsTaggedNotShortTTL() {
        let outcome = classifier.classify(text: "user@example.com", types: [PasteboardUTI.utf8PlainText])
        XCTAssertTrue(outcome.labels.contains(.email))
        XCTAssertEqual(outcome.rule, .tag)
    }

    func testPlainProseIsNotFlagged() {
        let outcome = classifier.classify(text: "Hello, can we meet at 3pm to review the rate-limit fix?",
                                          types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .tag)
        XCTAssertTrue(outcome.labels.isEmpty)
    }
}
