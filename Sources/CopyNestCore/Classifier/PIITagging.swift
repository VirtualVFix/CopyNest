// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import NaturalLanguage

/// The PII detection seam. Injected into `Classifier` so the stage's ordering and rule logic stay
/// pure/unit-testable (a fake returns canned labels) while the real impl runs Apple's on-device
/// NLTagger (person names) + NSDataDetector (phone / postal address). Mirrors the
/// ScreenRecordingDetector split: the live OS call is one impl, the decision is tested through a fake.
public protocol PIITagging: Sendable {
    /// The PII labels present in `text`, a subset of {.personName, .phoneNumber, .postalAddress}.
    /// Never returns .email (FormatMatcher owns that, upstream of this stage). On-device, no network.
    func labels(in text: String) -> Set<ClassifierLabel>
}

/// Production PII tagger. EN-only person-name recognition for v1 (NLTagger NER is language-specific);
/// phone/address via NSDataDetector are language-agnostic. Fully on-device; no permission, no network.
public struct SystemPIITagger: PIITagging {
    /// NSDataDetector is reusable and (per Apple) safe to reuse for matching; build it once. Requests
    /// ONLY phone + address types, so email/link never re-enter (FormatMatcher already emits .email).
    private static let dataDetector = try? NSDataDetector(
        types: NSTextCheckingResult.CheckingType.phoneNumber.rawValue
             | NSTextCheckingResult.CheckingType.address.rawValue
    )

    public init() {}

    public func labels(in text: String) -> Set<ClassifierLabel> {
        Self.personNames(in: text).union(Self.phoneAndAddress(in: text))
    }

    /// NLTagger .nameType → .personName. EN-gated: only run when the dominant language is English
    /// (v1 scope; RU/ES/DE/FR is feature-08b). .placeName/.organizationName are intentionally
    /// dropped (noisy, not PII in our sense).
    private static func personNames(in text: String) -> Set<ClassifierLabel> {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard recognizer.dominantLanguage == .english else { return [] }

        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        tagger.setLanguage(.english, range: text.startIndex..<text.endIndex)
        var found: Set<ClassifierLabel> = []
        let options: NLTagger.Options = [.omitWhitespace, .omitPunctuation, .joinNames]
        tagger.enumerateTags(in: text.startIndex..<text.endIndex,
                             unit: .word, scheme: .nameType, options: options) { tag, _ in
            if tag == .personalName { found.insert(.personName) }
            // .placeName / .organizationName: dropped in v1.
            return !found.contains(.personName) // stop enumerating once a name is found
        }
        return found
    }

    /// NSDataDetector → .phoneNumber / .postalAddress. Language-agnostic.
    private static func phoneAndAddress(in text: String) -> Set<ClassifierLabel> {
        guard let detector = dataDetector else { return [] }
        var found: Set<ClassifierLabel> = []
        let range = NSRange(text.startIndex..., in: text)
        detector.enumerateMatches(in: text, range: range) { match, _, stop in
            switch match?.resultType {
            case .phoneNumber: found.insert(.phoneNumber)
            case .address:     found.insert(.postalAddress)
            default:           break
            }
            if found.contains(.phoneNumber) && found.contains(.postalAddress) { stop.pointee = true }
        }
        return found
    }
}
