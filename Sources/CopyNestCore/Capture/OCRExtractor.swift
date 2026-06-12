// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The seam between the capture pipeline and Vision. Unit tests inject a fake
/// (Vision is not reliably runnable headless and its output is nondeterministic);
/// production wires VisionOCRExtractor. nil = the image contains no recognizable
/// text (distinct from a throw, which is a recognition failure).
public protocol OCRExtracting: Sendable {
    func recognizeText(in imageData: Data) async throws -> String?
}

#if canImport(Vision)
import Vision

/// Vision-backed extractor over the macOS 15 Swift API. RecognizeTextRequest is a
/// Sendable struct with an async perform(on: Data): no request-handler class, no
/// continuation shim under strict concurrency, and the bytes stay in memory (no
/// temp file). On-device; no permission or entitlement involved.
public struct VisionOCRExtractor: OCRExtracting {
    public init() {}

    public func recognizeText(in imageData: Data) async throws -> String? {
        var request = RecognizeTextRequest()
        // Pinned explicitly so an OS default change can't silently alter behavior.
        request.recognitionLevel = .accurate        // background task: quality over speed
        request.automaticallyDetectsLanguage = true  // screenshots carry arbitrary languages
        request.usesLanguageCorrection = true
        let observations = try await request.perform(on: imageData)
        let lines = observations.compactMap { $0.topCandidates(1).first?.string }
        let joined = lines.joined(separator: "\n")
        return joined.isEmpty ? nil : joined
    }
}
#endif
