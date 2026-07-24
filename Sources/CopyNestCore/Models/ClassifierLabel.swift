// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

public enum ClassifierLabel: String, Codable, Hashable, Sendable, CaseIterable {
    case apiKey = "ApiKey"
    case jwt = "JWT"
    case awsKey = "AWSKey"
    case gcpServiceAccount = "GCPServiceAccount"
    case sshPrivateBlock = "SSHPrivateBlock"
    case creditCard = "CreditCard"
    case iban = "IBAN"
    case ssn = "SSN"
    case githubPAT = "GithubPAT"
    case slackToken = "SlackToken"
    case dotenvLine = "DotEnvLine"
    case bearerToken = "BearerToken"
    case highEntropySecret = "HighEntropySecret"
    case hexSecret = "HexSecret"
    case personName = "PersonName"
    case postalAddress = "PostalAddress"
    case phoneNumber = "PhoneNumber"
    case email = "Email"

    /// True for labels that indicate the clip is a secret/credential and should
    /// be filed under PrimaryType.credential (drives the Credentials filter + short TTL).
    public var isCredentialShape: Bool {
        switch self {
        case .apiKey, .jwt, .awsKey, .gcpServiceAccount, .sshPrivateBlock,
             .creditCard, .githubPAT, .slackToken, .dotenvLine, .bearerToken,
             .highEntropySecret, .hexSecret:
            return true
        case .iban, .ssn, .personName, .postalAddress, .phoneNumber, .email:
            return false
        }
    }

    /// True only for the v1 PII set: person names, postal addresses, phone numbers, and email. These
    /// file under PrimaryType.personalInfo so the clip is filterable + carries the Personal-Info category
    /// TTL; PII is tagged, never dropped (design §6.3 layer 5). Other personal-ish shapes (SSN, IBAN) are
    /// intentionally NOT in the v1 set (they file under .text; a later pass may promote them).
    public var isPII: Bool {
        switch self {
        case .personName, .postalAddress, .phoneNumber, .email:
            return true
        case .apiKey, .jwt, .awsKey, .gcpServiceAccount, .sshPrivateBlock, .creditCard, .iban, .ssn,
             .githubPAT, .slackToken, .dotenvLine, .bearerToken, .highEntropySecret, .hexSecret:
            return false
        }
    }
}

public enum RedactionRule: String, Codable, Hashable, Sendable {
    case drop
    case storeMasked
    case shortTTL
    case tag
}

public struct ClassificationOutcome: Hashable, Sendable {
    public let labels: Set<ClassifierLabel>
    public let rule: RedactionRule
    public let reason: String

    public init(labels: Set<ClassifierLabel>, rule: RedactionRule, reason: String) {
        self.labels = labels
        self.rule = rule
        self.reason = reason
    }

    public static let none = ClassificationOutcome(labels: [], rule: .tag, reason: "no-match")
}
