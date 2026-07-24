// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public struct Classifier: ClassifierProtocol {
    private let entropyThreshold: Double
    private let minHighEntropyLength: Int
    private let pii: PIITagging
    /// Fix-18 floor: single-case hex below this reads as a color code / short word, not a secret.
    private static let minHexSecretLength = 32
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
            // Fix-18: a single-case hex-only candidate >= 32 chars can also match IBAN's
            // shape (2 letters + 2 digits + alphanumeric tail), but a real hex-only IBAN
            // (letters confined to A-F, e.g. DE/AD/AE/BE) tops out around 24 chars, so at
            // >= 32 it structurally cannot be a genuine IBAN. Prefer the protective
            // hex-secret read: a false positive here costs one reveal click, a miss ships
            // a credential previewable and full-text indexed (CLAUDE.md §6). Scoped to
            // formatLabels == [.iban] so no other FormatMatcher rule's precedence changes.
            if formatLabels == [.iban], let outcome = hexSecretOutcome(in: text) {
                return outcome
            }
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

        if let outcome = hexSecretOutcome(in: text) {
            return outcome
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

    /// Shared by both call sites in classify() so the "hex>=N" outcome is built in one place.
    private func hexSecretOutcome(in text: String) -> ClassificationOutcome? {
        hexSecretMatch(in: text).map {
            ClassificationOutcome(labels: [$0], rule: .shortTTL, reason: "hex>=\(Self.minHexSecretLength)")
        }
    }

    /// Fix-18: the flat 4.0 bits/char threshold above is the theoretical max for hex's
    /// 16-symbol alphabet, so a real hex token never crosses it (a 64-char hex secret
    /// measures ~3.79). This shape rule catches what the entropy check structurally can't.
    private func hexSecretMatch(in text: String) -> ClassifierLabel? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= Self.minHexSecretLength,
              !trimmed.contains(where: { $0.isWhitespace }),
              trimmed.allSatisfy(\.isHexDigit)
        else { return nil }

        // 0-9 is a hex subset; exclude pure-digit runs so Luhn/PII keep owning them.
        guard trimmed.contains(where: { !$0.isNumber }) else { return nil }

        let hasLower = trimmed.contains(where: \.isLowercase)
        let hasUpper = trimmed.contains(where: \.isUppercase)
        // Single-case only; a dash (or any non-hex char) already failed allSatisfy above,
        // which is also why dashed UUIDs need no dedicated exclusion path.
        guard !(hasLower && hasUpper) else { return nil }

        return .hexSecret
    }
}
