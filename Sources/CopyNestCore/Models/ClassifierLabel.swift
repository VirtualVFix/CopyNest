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
    case personName = "PersonName"
    case postalAddress = "PostalAddress"
    case phoneNumber = "PhoneNumber"
    case email = "Email"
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
