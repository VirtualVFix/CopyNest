// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

enum FormatMatcher {
    static let patterns: [(ClassifierLabel, String)] = [
        (.jwt, #"\beyJ[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\.[A-Za-z0-9_-]+\b"#),
        (.awsKey, #"\bAKIA[0-9A-Z]{16}\b"#),
        (.githubPAT, #"\bghp_[A-Za-z0-9]{36,}\b"#),
        (.slackToken, #"\bxox[baprs]-[A-Za-z0-9-]{10,}\b"#),
        (.bearerToken, #"(?i)\bAuthorization:\s*Bearer\s+[A-Za-z0-9._-]+\b"#),
        (.dotenvLine, #"(?m)^[A-Z][A-Z0-9_]{2,}=.+$"#),
        (.sshPrivateBlock, #"-----BEGIN (?:OPENSSH|RSA|DSA|EC|PGP) PRIVATE KEY-----"#),
        (.gcpServiceAccount, #""type":\s*"service_account""#),
        // .email is owned HERE, upstream of the PII stage (Classifier runs FormatMatcher first and
        // returns early on any hit), so SystemPIITagger never re-emits it.
        (.email, #"\b[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}\b"#),
        (.ssn, #"\b\d{3}-\d{2}-\d{4}\b"#),
        (.iban, #"\b[A-Z]{2}\d{2}[A-Z0-9]{1,30}\b"#),
        (.apiKey, #"(?i)\b(api[_-]?key|secret)["':=\s]+[A-Za-z0-9._-]{16,}"#)
    ]

    static func allMatches(in text: String) -> Set<ClassifierLabel> {
        var result: Set<ClassifierLabel> = []
        for (label, pattern) in patterns {
            if matches(pattern: pattern, in: text) {
                result.insert(label)
            }
        }
        if containsLuhnValidCardNumber(text) {
            result.insert(.creditCard)
        }
        return result
    }

    private static func matches(pattern: String, in text: String) -> Bool {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    static func containsLuhnValidCardNumber(_ text: String) -> Bool {
        let pattern = #"\b(?:\d[ -]*?){13,19}\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return false }
        let range = NSRange(text.startIndex..., in: text)
        let matches = regex.matches(in: text, range: range)
        for match in matches {
            guard let r = Range(match.range, in: text) else { continue }
            let digits = text[r].filter { $0.isNumber }
            if digits.count >= 13, digits.count <= 19, Luhn.isValid(String(digits)) {
                return true
            }
        }
        return false
    }
}

enum Luhn {
    static func isValid(_ number: String) -> Bool {
        var sum = 0
        let reversed = number.reversed().map { String($0) }
        for (i, char) in reversed.enumerated() {
            guard let digit = Int(char) else { return false }
            if i % 2 == 1 {
                let doubled = digit * 2
                sum += doubled > 9 ? doubled - 9 : doubled
            } else {
                sum += digit
            }
        }
        return sum % 10 == 0
    }
}
