// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct Classifier: ClassifierProtocol {
    private let entropyThreshold: Double
    private let minHighEntropyLength: Int
    private let pii: PIITagging
    /// Cap the text handed to the OS taggers. 8 KB covers any contact-card-sized clip while bounding
    /// NLTagger/NSDataDetector to a few ms on the capture path; a multi-MB paste is prose/code, not
    /// a name+phone+address, so scanning its tail buys no PII signal.
    private static let piiScanCap = 8192

    public init(
        entropyThreshold: Double = 4.0,
        minHighEntropyLength: Int = 20,
        pii: PIITagging = SystemPIITagger()        // defaulted → existing Classifier() calls unchanged
    ) {
        self.entropyThreshold = entropyThreshold
        self.minHighEntropyLength = minHighEntropyLength
        self.pii = pii
    }

    public func classify(text: String?, types: [String]) -> ClassificationOutcome {
        for type in types {
            if let marker = PasteboardMarker(rawValue: type), marker.isSkipMarker {
                return ClassificationOutcome(labels: [], rule: .drop, reason: "marker:\(marker.rawValue)")
            }
        }

        guard let text, !text.isEmpty else {
            return .none
        }

        let formatLabels = FormatMatcher.allMatches(in: text)
        if !formatLabels.isEmpty {
            let isCredential = formatLabels.contains { $0.isCredentialShape }
            return ClassificationOutcome(
                labels: formatLabels,
                rule: isCredential ? .shortTTL : .tag,
                reason: "format:\(formatLabels.map(\.rawValue).joined(separator: ","))"
            )
        }

        if let entropyLabel = entropyMatch(in: text) {
            return ClassificationOutcome(labels: [entropyLabel], rule: .shortTTL, reason: "entropy>=\(entropyThreshold)")
        }

        // PII stage (layer 5): runs ONLY on text the format + entropy layers did not claim (they
        // return early), so it never double-emits .email (FormatMatcher owns it). Tag-only, never
        // .drop / .shortTTL. prefix() clamps to the cap (and returns the whole string when shorter)
        // without an O(n) full count of a multi-MB paste.
        let scanText = String(text.prefix(Self.piiScanCap))
        let piiLabels = pii.labels(in: scanText)
        if !piiLabels.isEmpty {
            return ClassificationOutcome(
                labels: piiLabels,
                rule: .tag,
                reason: "pii:\(piiLabels.map(\.rawValue).sorted().joined(separator: ","))"
            )
        }

        return .none
    }

    private func entropyMatch(in text: String) -> ClassifierLabel? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= minHighEntropyLength,
              !trimmed.contains(where: { $0.isWhitespace })
        else { return nil }

        let entropy = ShannonEntropy.bitsPerChar(trimmed)
        return entropy >= entropyThreshold ? .highEntropySecret : nil
    }
}
