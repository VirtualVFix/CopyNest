// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import CryptoKit
@testable import CopyNestCore

/// fix-16 red step, phase 2 (framing): the pure v2 fingerprint-input helper that length-prefixes
/// each `uti || payload` pair and domain-tags the whole input, closing the unframed-concatenation
/// collision and folding the UTI into the digest. Fixed byte literals only, no DB, no time.
///
/// The tests call `CaptureCoordinator.fingerprintInput(_:)` (static, internal,
/// `[(uti: String, payload: Data)] -> Data`); it does not exist yet, so this file is compile-red
/// until green adds it. (If green instead names it `FingerprintV2.input`, update the call sites.)
final class FingerprintV2Tests: XCTestCase {
    // E10. SECURITY PIN: the framing-collision defect. Two DIFFERENT clips whose payloads
    // concatenate to the same bytes ({"ab","c"} vs {"a","bc"}) MAC-collide under the old unframed
    // input; length-prefix framing makes them fingerprint differently.
    func testFramingSeparatesPairBoundaries() {
        XCTAssertEqual(Data("ab".utf8) + Data("c".utf8), Data("a".utf8) + Data("bc".utf8),
                       "precondition: the unframed concatenation is identical, which is the collision fix-16 closes")
        let a = CaptureCoordinator.fingerprintInput([(uti: "t.1", payload: Data("ab".utf8)),
                                                     (uti: "t.2", payload: Data("c".utf8))])
        let b = CaptureCoordinator.fingerprintInput([(uti: "t.1", payload: Data("a".utf8)),
                                                     (uti: "t.2", payload: Data("bc".utf8))])
        XCTAssertNotEqual(a, b, "length-prefix framing separates the pair boundaries")
    }

    // E11. The UTI is part of the input: identical payload bytes under different type lists differ.
    func testFramingIncludesUTI() {
        let payload = Data("same bytes".utf8)
        let x = CaptureCoordinator.fingerprintInput([(uti: PasteboardUTI.utf8PlainText, payload: payload)])
        let y = CaptureCoordinator.fingerprintInput([(uti: "public.rtf", payload: payload)])
        XCTAssertNotEqual(x, y, "the same bytes under a different UTI fingerprint differently")
    }

    // E12. The amnesty mechanism bytes: the input begins with the fixed 14-byte v2 domain tag, so a
    // v1 digest can never be confused with a v2 digest.
    func testFramingInputStartsWithV2DomainTag() {
        let tag = Data("copynest.fp.v2".utf8)
        XCTAssertEqual(tag.count, 14, "the domain tag is a fixed 14 ASCII bytes")
        let input = CaptureCoordinator.fingerprintInput([(uti: "t.1", payload: Data("hello".utf8))])
        XCTAssertEqual(input.prefix(tag.count), tag, "the v2 input is domain-separated by the fixed tag")
    }

    // E13. The one-time dedupe amnesty at unit level: the v1 digest (a MAC over the raw payload
    // concatenation) and the v2 digest (a MAC over the framed input) of the SAME clip never match,
    // so a pre-fix row is simply never bumped by a new-format capture. No plaintext recompute.
    func testV1DigestNeverMatchesV2DigestForSameContent() {
        let crypto = CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        let pairs: [(uti: String, payload: Data)] = [(uti: PasteboardUTI.utf8PlainText, payload: Data("secret value".utf8))]
        let v1RawConcat = pairs.reduce(Data()) { $0 + $1.payload }
        let v1 = crypto.mac(v1RawConcat)
        let v2 = crypto.mac(CaptureCoordinator.fingerprintInput(pairs))
        XCTAssertNotEqual(v1, v2, "the v1 and v2 fingerprints of identical content differ (the amnesty)")
    }

    // COVERAGE (framing edge, empty payload): a zero-length payload is still length-prefixed, so
    // an empty payload is distinguishable from a one-byte payload, and a shorter UTI can never run
    // into a longer UTI's bytes even when both payloads are empty. Nothing collapses to the same
    // input just because a field is empty.
    func testFramingEmptyPayloadStaysInjective() {
        let emptyA = CaptureCoordinator.fingerprintInput([(uti: "a", payload: Data())])
        let emptyAB = CaptureCoordinator.fingerprintInput([(uti: "ab", payload: Data())])
        XCTAssertNotEqual(emptyA, emptyAB,
                          "the uti length prefix separates \"a\"/\"ab\" even when both payloads are empty")
        let nonEmptyA = CaptureCoordinator.fingerprintInput([(uti: "a", payload: Data("x".utf8))])
        XCTAssertNotEqual(emptyA, nonEmptyA,
                          "an empty payload and a one-byte payload under the same uti fingerprint differently")
    }

    // COVERAGE (framing edge, empty UTI): the classic swap the framing must separate. Without
    // length prefixes, an empty uti carrying payload "x" and a uti "x" carrying an empty payload
    // are the same raw bytes ("x"); the be64 prefixes on BOTH fields keep them distinct.
    func testFramingEmptyUTIDoesNotCollideWithEmptyPayload() {
        let emptyUTI = CaptureCoordinator.fingerprintInput([(uti: "", payload: Data("x".utf8))])
        let emptyPayload = CaptureCoordinator.fingerprintInput([(uti: "x", payload: Data())])
        XCTAssertNotEqual(emptyUTI, emptyPayload,
                          "an empty uti with payload \"x\" and uti \"x\" with an empty payload must not collide")
    }

    // COVERAGE (multi-pair order, per plan A): the same representations advertised in a different
    // order fingerprint differently. A false-negative dedupe (two rows) is harmless; a false match
    // would bump the wrong row, so order must be part of the input.
    func testFramingIsOrderSensitiveAcrossPairs() {
        let forward = CaptureCoordinator.fingerprintInput([(uti: "t.1", payload: Data("1".utf8)),
                                                           (uti: "t.2", payload: Data("2".utf8))])
        let reversed = CaptureCoordinator.fingerprintInput([(uti: "t.2", payload: Data("2".utf8)),
                                                           (uti: "t.1", payload: Data("1".utf8))])
        XCTAssertNotEqual(forward, reversed, "the same pairs in a different advertised order fingerprint differently")
    }

    // COVERAGE (be64 boundary): the payload length is a fixed 8-byte BIG-endian prefix. Inspect the
    // exact prefix bytes for lengths 255 and 256 -- the carry from the low byte into the next one is
    // the boundary a narrower or little-endian encoding would get wrong. The prefix sits right after
    // the 14-byte tag and an empty-uti prefix (8 zero bytes), so the payload-length prefix is bytes
    // 22..<30. Fixed literals, no loop over large data.
    func testFramingPayloadLengthIsEightByteBigEndian() {
        let tagLen = "copynest.fp.v2".utf8.count            // 14
        let payloadLenStart = tagLen + 8                    // after the be64(0) empty-uti length
        let payloadLenRange = payloadLenStart ..< payloadLenStart + 8

        let at255 = CaptureCoordinator.fingerprintInput([(uti: "", payload: Data(count: 255))])
        XCTAssertEqual(Array(at255[payloadLenRange]), [0, 0, 0, 0, 0, 0, 0, 0xFF],
                       "255 encodes as a big-endian 8-byte prefix ending in 0xFF")

        let at256 = CaptureCoordinator.fingerprintInput([(uti: "", payload: Data(count: 256))])
        XCTAssertEqual(Array(at256[payloadLenRange]), [0, 0, 0, 0, 0, 0, 0x01, 0x00],
                       "256 carries into the next byte (0x01 0x00): the width is 8 bytes and the order is big-endian")
    }
}
#endif
