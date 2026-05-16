import Foundation

public struct Classifier: ClassifierProtocol {
    private let allowedCredentialSources: Set<String>
    private let entropyThreshold: Double
    private let minHighEntropyLength: Int

    public init(
        allowedCredentialSources: Set<String> = AppSettings.defaultDeniedBundleIDs,
        entropyThreshold: Double = 4.0,
        minHighEntropyLength: Int = 20
    ) {
        self.allowedCredentialSources = allowedCredentialSources
        self.entropyThreshold = entropyThreshold
        self.minHighEntropyLength = minHighEntropyLength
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

private extension ClassifierLabel {
    var isCredentialShape: Bool {
        switch self {
        case .apiKey, .jwt, .awsKey, .gcpServiceAccount, .sshPrivateBlock,
             .creditCard, .githubPAT, .slackToken, .dotenvLine, .bearerToken,
             .highEntropySecret:
            return true
        case .iban, .ssn, .personName, .postalAddress, .phoneNumber, .email:
            return false
        }
    }
}
