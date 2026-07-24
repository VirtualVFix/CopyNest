// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import CopyNestCore

/// Fix-18: alphabet-aware entropy for single-case hex secrets.
///
/// SECURITY PIN (CLAUDE.md §6). This rule decides whether a copied hex API key /
/// session token is filed as a credential (masked preview, not indexed, short TTL)
/// or stored as plain `.text` (previewable, full-text indexed, 7-day TTL). The flat
/// 4.0 bits/char entropy threshold is the theoretical maximum for a 16-symbol
/// alphabet, so a real random hex token always measures below it (64-char ~3.79,
/// 32-char ~3.48; see the fixed literals below) and lands as plain `.text` today.
/// A miss leaks a secret into a searchable, long-lived, plaintext-previewable row.
/// A false positive only costs one reveal click, so the rule errs toward masking.
///
/// Table-driven, mirroring `LuhnTests`. Fixed string literals only (determinism).
/// The secret-shaped table is the RED set: those inputs classify plain `.text`
/// against the current classifier and must flip to credential-shaped. The
/// stays-`.text` table is regression/discipline guards that pass today and must
/// keep passing.
final class ClassifierHexEntropyTests: XCTestCase {
    /// PII off so the matrix exercises only the format + entropy/hex layers and is
    /// deterministic across OS NER model updates. Mirrors the rationale on
    /// `ClassifierTests.testPlainProseIsNotFlagged`. It also keeps the digits-only
    /// guard case honest: without it, `NSDataDetector` could tag a long digit run as
    /// a phone and mask the real question (does the hex rule steal digits-only?).
    private let classifier = Classifier(pii: NoopHexTagger())

    private struct HexCase {
        let name: String
        let input: String
        let file: StaticString
        let line: UInt
        init(_ name: String, _ input: String, file: StaticString = #filePath, line: UInt = #line) {
            self.name = name
            self.input = input
            self.file = file
            self.line = line
        }
    }

    // Shared literals. Case is meaningful: the rule targets SINGLE-case hex, so the
    // upper/lower variants must both flip. `s64` is sha256("test"); `s40git` is a
    // git-SHA-shaped 40-hex; `s32md5` is an md5-shaped 32-hex; `s32uuidNoDash` is a
    // canonical UUID with its dashes stripped (32 bare hex).
    private static let s64lower = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"
    private static let s64upper = "9F86D081884C7D659A2FEAA0C55AD015A3BF4F1B2B0B822CD15D6C15B0F00A08"
    private static let s40git = "da39a3ee5e6b4b0d3255bfef95601890afd80709"
    private static let s32md5 = "5d41402abc4b2a76b9719d911017c592"
    private static let s32uuidNoDash = "550e8400e29b41d4a716446655440000"
    private static let hex31 = "9f86d081884c7d659a2feaa0c55ad01"

    // Fix-18 coverage literals. Unicode forms are built from scalar escapes (fixed +
    // ASCII-safe in-source): U+FF10..FF19 = fullwidth digits, U+FF41..FF46 = fullwidth
    // a-f, U+0660.. = Arabic-Indic digits. The mixed-case + IBAN-shaped tokens exercise
    // the both-cases guard and the FormatMatcher precedence steal.
    private static let fwDigits32 = String(repeating: "\u{FF10}\u{FF11}\u{FF12}\u{FF13}", count: 8)   // 32 fullwidth digits
    private static let fwHexToken32 = String(repeating: "\u{FF10}\u{FF41}\u{FF12}\u{FF43}", count: 8)  // 32 fullwidth digits+letters, single-case
    private static let arabicIndic32 = String(repeating: "\u{0660}\u{0661}\u{0662}\u{0663}", count: 8) // 32 Arabic-Indic digits
    private static let lettersOnly32 = String(repeating: "abcdefab", count: 4)                         // 32 lowercase a-f, no digit
    private static let allSame32 = String(repeating: "a", count: 32)                                   // near-zero entropy
    private static let mixedCase64 = String(repeating: "deadBEEF", count: 8)                           // both-case hex, 64
    private static let ibanShapedHexUpper32 = "DE12CAFEBABEDEADBEEF0123456789AB"                       // uppercase hex that matches the IBAN regex

    // MARK: - Secret-shaped (RED: these classify plain .text today, must flip)

    func testSingleCaseHexSecretsAreCredentialShaped() {
        let cases: [HexCase] = [
            HexCase("sha256-lowercase-64", Self.s64lower),
            HexCase("sha256-uppercase-64", Self.s64upper),
            // The plan deliberately accepts the 40-hex git-SHA false positive: a
            // credential-shaped row is maskable/revealable, never dropped.
            HexCase("git-sha-lowercase-40", Self.s40git),
            HexCase("md5-hex-lowercase-32-exact-floor", Self.s32md5),
            // Un-dashed 32-hex UUID: hex-only (no dashes), so it is NOT the canonical
            // dashed-UUID exclusion. Accepted false positive per the contract.
            HexCase("undashed-uuid-32-bare-hex", Self.s32uuidNoDash),
            // Surrounding whitespace must be trimmed exactly like the existing entropy
            // rule does (`trimmingCharacters(in: .whitespacesAndNewlines)`), leaving a
            // pure 64-hex token.
            HexCase("sha256-64-surrounded-by-whitespace", "  \n" + Self.s64lower + "\t\n "),
        ]
        for c in cases {
            assertCredentialShaped(c)
        }
    }

    /// End-to-end credential-shape pin at the classifier level: a 64-hex token drives
    /// the same output that masks the preview, keeps the row out of the search index,
    /// and files it under the short (credential) TTL. Mirrors how the existing
    /// credential tests assert (rule == .shortTTL + a credential-shape label), without
    /// pinning the exact label name so the green step may reuse `.highEntropySecret`
    /// or introduce a dedicated hex label.
    func testSixtyFourHexTokenIsCredentialShapedEndToEnd() {
        let outcome = classifier.classify(text: Self.s64lower, types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .shortTTL, "64-hex token must be filed under the short credential TTL, not the 7-day .text TTL")
        XCTAssertTrue(
            outcome.labels.contains { $0.isCredentialShape },
            "64-hex token must carry a credential-shape label (drives masked preview + not-indexed)"
        )
    }

    /// The length floor is exactly 32: 31 hex stays `.text`, 32 flips to secret-shaped.
    /// The 31-char side passes today (regression guard); the 32-char side is RED.
    func testHexLengthBoundaryAt32() {
        assertStaysText(HexCase("hex-31-one-below-floor", Self.hex31))
        assertCredentialShaped(HexCase("hex-32-at-floor", Self.s32md5))
    }

    // MARK: - Stays .text (regression + discipline guards: PASS today, must keep)

    func testNonSecretHexShapesStayText() {
        let cases: [HexCase] = [
            // Canonical dashed UUID (8-4-4-4-12), lower and upper. The contract keeps
            // these as .text. Note: "hex-only" means NO dashes, so any dashed string is
            // already not hex-only; the canonical-UUID exclusion is subsumed by the
            // no-dash requirement. These two document that boundary.
            HexCase("canonical-uuid-lowercase-dashed", "550e8400-e29b-41d4-a716-446655440000"),
            HexCase("canonical-uuid-uppercase-dashed", "550E8400-E29B-41D4-A716-446655440000"),
            // Short hex: color codes / small words below the 32 floor.
            HexCase("hex-color-6", "a1b2c3"),
            HexCase("hex-word-8-deadbeef", "deadbeef"),
            // Digits-only is a subset of hex (0-9), so the new rule MUST exclude it:
            // Luhn owns cards, PII owns phones. 32 digits here to prove length alone
            // does not make a digit run secret-shaped.
            HexCase("digits-only-32", "12345678901234567890123456789012"),
            // 31 hex is one below the floor (also asserted in testHexLengthBoundaryAt32).
            HexCase("hex-31-one-below-floor", Self.hex31),
            // 64 hex with a single non-hex char ('z'): not hex-only, stays under the old
            // rules (its entropy is still 3.85 < 4.0, so the unchanged entropy rule does
            // not fire either).
            HexCase("hex-64-with-one-nonhex-char", Self.s64lower.dropLast() + "z"),
            // Internal whitespace: the existing entropy rule rejects a candidate whose
            // trimmed form still contains whitespace; the hex rule must apply the same
            // discipline (a two-token string is not a single hex secret).
            HexCase(
                "hex-64-split-by-internal-space",
                "9f86d081884c7d659a2feaa0c55ad015 a3bf4f1b2b0b822cd15d6c15b0f00a08"
            ),
        ]
        for c in cases {
            assertStaysText(c)
        }
    }

    // MARK: - Unicode honesty (pin the ACTUAL Character-property behavior, verified vs SDK)

    /// The digits-only exclusion (`guard trimmed.contains(where: { !$0.isNumber })`) keys on
    /// `Character.isNumber`, which is Unicode-numeric: a run of FULLWIDTH digits (U+FF10..) is
    /// `.isNumber`, so the guard rejects it exactly like ASCII "0-9 only" and it never reaches
    /// .hexSecret. Arabic-Indic digits are not `.isHexDigit` at all, so they fail the earlier
    /// `allSatisfy(isHexDigit)`. Neither `Int()`-parses, so the Luhn/card path cannot pick them
    /// up either (ICU `\d` matches them, but `Luhn.isValid` returns false on a non-ASCII digit).
    /// Both stay plain .text -- safely rejected, no false positive.
    func testUnicodeDigitRunsAreRejectedNotHexSecrets() {
        assertStaysText(HexCase("fullwidth-digits-32-unicode-numeric-excluded", Self.fwDigits32))
        assertStaysText(HexCase("arabic-indic-digits-32-not-hexdigit", Self.arabicIndic32))
    }

    /// ACCEPTED FALSE POSITIVE, pinned honestly. `Character.isHexDigit` returns true for the
    /// fullwidth Latin letters a-f/A-F, and those letters carry `.isLowercase`/`.isUppercase`,
    /// so a 32-char single-case fullwidth hex token (digits + letters) satisfies every arm of
    /// the rule and flips to secret-shaped. No real secret is copied as fullwidth glyphs, so
    /// this is a false positive -- but a credential-shaped row is maskable/revealable, never
    /// dropped, so the cost is one reveal click, the same trade the git-SHA/UUID false
    /// positives already accept. The rule masks it rather than risk a miss. NOT a bug.
    func testFullwidthHexLettersFlipAsAcceptedFalsePositive() {
        assertCredentialShaped(HexCase("fullwidth-hex-token-32-accepted-fp", Self.fwHexToken32))
    }

    // MARK: - Shape rule, not entropy rule (single-case arms with near-zero entropy)

    /// The rule is structural (single-case hex >= 32), NOT entropy-gated: an all-'a' run
    /// (entropy 0.0) and a letters-only a-f run both flip to secret-shaped. Pinned as the
    /// contract's deliberate behavior -- these are secret-SHAPED though not high-entropy, and
    /// masking a low-entropy shape only costs a reveal click.
    func testLowEntropySingleCaseHexIsStillSecretShaped() {
        assertCredentialShaped(HexCase("all-same-char-a-x32-zero-entropy", Self.allSame32))
        assertCredentialShaped(HexCase("letters-only-lowercase-af-32", Self.lettersOnly32))
    }

    /// The both-cases rejection arm (`guard !(hasLower && hasUpper)`) had no direct pin. A
    /// 64-char MIXED-case hex token (deadBEEF repeated) is rejected by that guard, and with
    /// entropy 2.5 < 4.0 the unchanged entropy rule does not fire either, so it stays plain
    /// .text under the old rules. This keeps the hex rule strictly single-case; real
    /// mixed-case/base64-ish tokens are the entropy stage's job.
    func testMixedCaseHexStaysTextViaBothCasesGuard() {
        assertStaysText(HexCase("mixed-case-hex-64-deadBEEF", Self.mixedCase64))
    }

    // MARK: - Boundary breadth (just past / well below the 32 floor, lone trailing newline)

    /// Widens the existing 31/32 boundary: 33 is just past the floor and flips; 30 is well
    /// below and stays; a lone trailing "\n" (the common single-line paste shape) is trimmed
    /// by `trimmingCharacters(in: .whitespacesAndNewlines)` so the 64-hex token underneath
    /// still flips.
    func testHexFloorBreadthAndTrailingNewlineTrim() {
        assertCredentialShaped(HexCase("hex-33-just-past-floor", String(Self.s64lower.prefix(33))))
        assertStaysText(HexCase("hex-30-well-below-floor", String(Self.s64lower.prefix(30))))
        assertCredentialShaped(HexCase("hex-64-lone-trailing-newline", Self.s64lower + "\n"))
    }

    // MARK: - FormatMatcher precedence (format wins before hexSecretMatch is ever consulted)

    /// classify() runs FormatMatcher FIRST and returns early on any hit, so hexSecretMatch is
    /// never reached when a format rule matches. `KEY=<hex value>` matches the dotenv format:
    /// the outcome is format-labeled (.dotenvLine), reason "format:", and carries NO .hexSecret
    /// label even though the value is a 64-hex token. Both labels are credential-shaped so the
    /// row is still masked -- this pins the ORDERING, not a leak.
    func testDotenvFormatWinsBeforeHexRule() {
        let outcome = classifier.classify(text: "SECRET=" + Self.s64lower, types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .shortTTL)
        XCTAssertTrue(outcome.labels.contains(.dotenvLine), "the dotenv format claims KEY=value first")
        XCTAssertFalse(outcome.labels.contains(.hexSecret), "hexSecretMatch is never consulted once a format rule hits")
        XCTAssertTrue(outcome.reason.hasPrefix("format:"), "the outcome is FormatMatcher's, not the hex stage's")
    }

    /// Fix-18: an uppercase hex token whose shape also matches the IBAN regex (two hex
    /// LETTERS, two digits, then <=30 more) sits at 32 chars here -- past any real hex-only
    /// IBAN, which tops out around 24 (DE 22, AD 24, AE 23, BE 16; see the regression guard
    /// below). The protective read wins: .hexSecret, not .iban, so the row is masked instead
    /// of shipped previewable and full-text indexed.
    func testHexSecretWinsOverIbanShapedUppercaseHex() {
        let outcome = classifier.classify(text: Self.ibanShapedHexUpper32, types: [PasteboardUTI.utf8PlainText])
        XCTAssertTrue(outcome.labels.contains(.hexSecret), "the >=32 hex-secret rule must win over the IBAN-shaped steal")
        XCTAssertFalse(outcome.labels.contains(.iban), "IBAN must not claim a candidate the hex-secret rule also matches")
        XCTAssertTrue(
            outcome.labels.contains { $0.isCredentialShape },
            "a hex-secret-shaped uppercase token must be masked, not filed as tag-only IBAN"
        )
        XCTAssertEqual(outcome.rule, .shortTTL, "hex-secret wins the credential-shape short TTL")
    }

    /// Regression guard: the fix above only fires when hexSecretMatch also fires, which
    /// requires >= 32 chars. A genuine hex-only IBAN (letters confined to A-F, e.g. DE/AD/
    /// AE/BE) tops out around 24 chars, so it never crosses the floor and keeps its .iban
    /// tag -- the published Deutsche Bundesbank example IBAN (22 chars) pins that the fix
    /// steals no real IBANs.
    func testGenuineHexOnlyIbanUnder32StaysIban() {
        let outcome = classifier.classify(text: "DE89370400440532013000", types: [PasteboardUTI.utf8PlainText])
        XCTAssertTrue(outcome.labels.contains(.iban), "a real 22-char DE IBAN is below the hex floor and keeps its IBAN tag")
        XCTAssertFalse(outcome.labels.contains(.hexSecret), "hexSecretMatch cannot fire below the 32-char floor")
        XCTAssertFalse(
            outcome.labels.contains { $0.isCredentialShape },
            "a genuine IBAN stays tag-only, not masked"
        )
        XCTAssertEqual(outcome.rule, .tag)
    }

    // MARK: - Label plumbing (.hexSecret raw value + isCredentialShape/isPII)

    /// The stored `labels_json` depends on the exact raw string; a rename would silently break
    /// decode of every masked hex row already on disk. Pin the raw value, the JSON round-trip,
    /// and the two flags the storage path reads directly (`.credential` filing + not-PII).
    func testHexSecretLabelPlumbing() throws {
        XCTAssertEqual(ClassifierLabel.hexSecret.rawValue, "HexSecret")
        XCTAssertTrue(ClassifierLabel.hexSecret.isCredentialShape, "drives .credential filing: masked + not indexed + short TTL")
        XCTAssertFalse(ClassifierLabel.hexSecret.isPII, "a secret is not v1 PII")
        let data = try JSONEncoder().encode([ClassifierLabel.hexSecret])
        XCTAssertEqual(String(decoding: data, as: UTF8.self), "[\"HexSecret\"]", "labels_json fidelity")
        XCTAssertEqual(try JSONDecoder().decode([ClassifierLabel].self, from: data), [.hexSecret])
    }

    // MARK: - Helpers

    private func assertCredentialShaped(_ c: HexCase) {
        let outcome = classifier.classify(text: c.input, types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(
            outcome.rule, .shortTTL,
            "\(c.name): single-case hex >= 32 must be credential-shaped (short TTL), got \(outcome.rule)",
            file: c.file, line: c.line
        )
        XCTAssertTrue(
            outcome.labels.contains { $0.isCredentialShape },
            "\(c.name): must carry a credential-shape label (masked preview, not indexed), got \(outcome.labels)",
            file: c.file, line: c.line
        )
    }

    private func assertStaysText(_ c: HexCase) {
        let outcome = classifier.classify(text: c.input, types: [PasteboardUTI.utf8PlainText])
        XCTAssertNotEqual(
            outcome.rule, .shortTTL,
            "\(c.name): must stay plain .text, not be masked as a credential",
            file: c.file, line: c.line
        )
        XCTAssertFalse(
            outcome.labels.contains { $0.isCredentialShape },
            "\(c.name): must not carry a credential-shape label, got \(outcome.labels)",
            file: c.file, line: c.line
        )
    }
}

/// No-op `PIITagging` so the hex matrix runs only the format + entropy/hex layers.
/// (`ClassifierTests` has a file-private equivalent; this is a local copy.)
private struct NoopHexTagger: PIITagging {
    func labels(in text: String) -> Set<ClassifierLabel> { [] }
}
