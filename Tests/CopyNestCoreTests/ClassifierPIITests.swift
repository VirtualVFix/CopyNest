// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import CryptoKit
@testable import CopyNestCore

/// Headless tests for the PII classifier stage (feature-08), driven by a fake
/// `PIITagging` so stage ordering, the `.tag` rule, the no-double-emit with
/// FormatMatcher, the `.personalInfo` derivation, and the 8 KB scan cap are proven
/// with NO dependency on the OS NLTagger/NSDataDetector. The real models are
/// exercised separately in `SystemPIITaggerTests`. This mirrors how
/// `ScreenRecordingDetector`'s pure decision is unit-tested through canned data
/// while the live `detect()` edge is exercised once.
final class ClassifierPIITests: XCTestCase {
    // MARK: 1. The PII stage emits rule .tag (never .shortTTL/.drop)

    func testPIIStageEmitsTagRule() {
        let classifier = Classifier(pii: StubPIITagger(returns: [.personName]))
        // Lowercase, name-free prose so neither FormatMatcher nor the entropy layer
        // claims it; the only signal is the stub's canned label.
        let outcome = classifier.classify(text: "please call me back tomorrow afternoon",
                                          types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .tag, "PII is tagged, never short-TTL'd or dropped")
        XCTAssertTrue(outcome.labels.contains(.personName))
        XCTAssertTrue(outcome.reason.hasPrefix("pii:"), "a PII outcome's reason names the stage")
    }

    func testPIIStageEmitsPhoneAndAddressWithTagRule() {
        let classifier = Classifier(pii: StubPIITagger(returns: [.phoneNumber, .postalAddress]))
        let outcome = classifier.classify(text: "here are the contact details below",
                                          types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .tag)
        XCTAssertTrue(outcome.labels.contains(.phoneNumber))
        XCTAssertTrue(outcome.labels.contains(.postalAddress))
    }

    // MARK: 2. Ordering: the PII stage runs AFTER entropy, BEFORE .none

    func testPIIStageRunsAfterEntropyBeforeNone() {
        // A high-entropy, whitespace-free token: the entropy stage claims it and
        // returns BEFORE the PII stage. The stub would return .personName, but it
        // must never be consulted; the recorder proves zero calls.
        let stub = RecordingStubPIITagger(returns: [.personName])
        let classifier = Classifier(pii: stub)
        let token = "x9F2vBq7Z3pLs6Wm4Yt8H1eK0NjQ"
        let outcome = classifier.classify(text: token, types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(outcome.rule, .shortTTL, "the entropy stage returns first")
        XCTAssertTrue(outcome.labels.contains(.highEntropySecret))
        XCTAssertEqual(stub.callCount, 0, "the entropy hit returns before the PII stage runs")
    }

    // MARK: 3. No double-emit: FormatMatcher owns .email, runs first, returns early

    func testFormatMatchBeatsPIIStage() {
        // An email is FormatMatcher's (stage 3); it returns early, so the PII stub
        // (even one that would wrongly return .email) is never reached.
        let stub = RecordingStubPIITagger(returns: [.email])
        let classifier = Classifier(pii: stub)
        let outcome = classifier.classify(text: "user@example.com", types: [PasteboardUTI.utf8PlainText])
        XCTAssertTrue(outcome.labels.contains(.email))
        XCTAssertEqual(outcome.rule, .tag)
        XCTAssertTrue(outcome.reason.hasPrefix("format:"), "the email outcome is FormatMatcher's, not the PII stage's")
        XCTAssertEqual(stub.callCount, 0, "FormatMatcher returns early, so the PII stage never runs for an email")
    }

    // MARK: 4. .personalInfo PrimaryType derivation (capture path)

    func testPIIStageProducesPersonalInfoPrimaryType() async {
        let store = FakeStore()
        let coordinator = makeCoordinator(
            store: store,
            classifier: Classifier(pii: StubPIITagger(returns: [.phoneNumber]))
        )
        let snapshot = plainTextSnapshot("call the office number")
        await coordinator.handle(snapshot: snapshot, sourceBundleID: nil, sourceAppName: nil)

        let inserted = await store.insertedCount
        XCTAssertEqual(inserted, 1, "a PII clip is stored normally")
        let primaryType = await store.lastPrimaryType
        XCTAssertEqual(primaryType, .personalInfo,
                       "a PII-only clip files under .personalInfo so it is filterable")
    }

    // MARK: 5. Credential shape files under .credential, not .personalInfo

    func testCredentialShapeFilesUnderCredentialNotPersonalInfo() async {
        // A real GitHub PAT: FormatMatcher emits .githubPAT (a credential shape) and
        // returns early, so the PII stub never runs. The row maps to .credential, never
        // .personalInfo, even though the stub would have tagged a name. (The credential-
        // over-PII precedence with BOTH labels in one outcome is the next test.)
        let store = FakeStore()
        let coordinator = makeCoordinator(
            store: store,
            classifier: Classifier(pii: StubPIITagger(returns: [.personName]))
        )
        let pat = "ghp_" + String(repeating: "A", count: 40)
        await coordinator.handle(snapshot: plainTextSnapshot(pat), sourceBundleID: nil, sourceAppName: nil)

        let primaryType = await store.lastPrimaryType
        XCTAssertEqual(primaryType, .credential, "a credential-shaped clip files under .credential")
    }

    func testCredentialBeatsPIIWhenBothLabelsPresent() async {
        // The derivation's precedence branch, contended: a single outcome carrying BOTH a
        // credential label and a PII label files under .credential (the stronger signal).
        let store = FakeStore()
        let coordinator = makeCoordinator(
            store: store,
            classifier: BothLabelsClassifier()
        )
        await coordinator.handle(snapshot: plainTextSnapshot("mixed signal clip"), sourceBundleID: nil, sourceAppName: nil)

        let primaryType = await store.lastPrimaryType
        XCTAssertEqual(primaryType, .credential,
                       "credential precedence: a credential + PII outcome is .credential, not .personalInfo")
    }

    // MARK: 6. A PII row is never auto-dropped (TTL is the category TTL, not 0)

    func testPIIRowIsNotAutoDropped() async {
        let store = FakeStore()
        let coordinator = makeCoordinator(
            store: store,
            classifier: Classifier(pii: StubPIITagger(returns: [.postalAddress]))
        )
        let before = Date()
        await coordinator.handle(snapshot: plainTextSnapshot("the mailing address is below"),
                                 sourceBundleID: nil, sourceAppName: nil)
        let after = Date()

        let inserted = await store.insertedCount
        XCTAssertEqual(inserted, 1, "a PII row is stored, not skipped")
        // .tag routes to settings.categoryTTLs[.personalInfo] (= .days(7)); never ttl == 0.
        // `lastExpiresAt` is Date?? (nil = no insert recorded; .some(nil) = a never-expiry row).
        let recordedExpiry = await store.lastExpiresAt
        guard let expiry = recordedExpiry, let expiry else {
            return XCTFail("a .personalInfo row carries the category TTL, not a nil/never expiry")
        }
        let sevenDays: TimeInterval = 7 * 86400
        XCTAssertEqual(expiry.timeIntervalSince(before), sevenDays, accuracy: after.timeIntervalSince(before) + 1,
                       "the expiry is the Personal-Info category TTL (7 days), not an immediate drop")
        XCTAssertGreaterThan(expiry, after, "the row outlives capture, nothing auto-dropped")
    }

    // MARK: 6b. A PII row's TTL follows its ESCALATED category, not the raw .text TTL

    // A PII clip is escalated to .personalInfo (committedType) but the raw classifier `primary`
    // stays .text. The stored row's TTL must follow the .personalInfo category, not .text. With
    // distinct TTLs (text: forever, personalInfo: 1h) the bug is visible: keying on the raw .text
    // would give the row a never-expiry; the escalated category must win.
    func testPIIRowFollowsPersonalInfoTTLNotTextTTL() async throws {
        var settings = AppSettings.default
        settings.categoryTTLs[.text] = .forever          // raw .text never expires
        settings.categoryTTLs[.personalInfo] = .hours(1)
        let store = FakeStore()
        let coordinator = makeCoordinator(
            store: store,
            classifier: Classifier(pii: StubPIITagger(returns: [.phoneNumber])),
            settings: settings
        )
        await coordinator.handle(snapshot: plainTextSnapshot("call the office number"),
                                 sourceBundleID: nil, sourceAppName: nil)
        let primaryType = await store.lastPrimaryType
        XCTAssertEqual(primaryType, .personalInfo)
        let recorded = await store.lastExpiresAt
        guard let expiry = recorded, let expiry else {
            return XCTFail("a PII row must expire under the .personalInfo TTL, not inherit the forever text TTL")
        }
        XCTAssertEqual(expiry.timeIntervalSinceNow, 3600, accuracy: 5,
                       "the PII row's TTL is the .personalInfo category (1h), not the raw .text TTL")
    }

    // MARK: 7. The 8 KB scan cap bounds the text handed to the tagger

    func testPIIScanCapAppliesToLongText() {
        let stub = RecordingStubPIITagger(returns: [])
        let classifier = Classifier(pii: stub)
        // 10 KB of name-free, whitespace-bearing prose (so neither FormatMatcher nor the
        // entropy stage claims it and the PII stage actually runs). The recorder captures
        // the length of the string the stage handed the tagger.
        let longText = String(repeating: "lorem ipsum dolor sit amet ", count: 400)
        XCTAssertGreaterThan(longText.count, 8192, "the fixture must exceed the cap to exercise it")
        _ = classifier.classify(text: longText, types: [PasteboardUTI.utf8PlainText])
        guard let handed = stub.lastLength else { return XCTFail("the PII stage was never reached") }
        // The invariant: the input is bounded (the tail is dropped), not the full clip. The
        // exact figure tracks Classifier.piiScanCap (private to the source, so duplicated here).
        XCTAssertLessThan(handed, longText.count, "the tail past the cap is not scanned")
        XCTAssertEqual(handed, 8192, "the PII stage caps its input to the leading 8 KB")
    }

    func testPIIScanReceivesFullShortText() {
        let stub = RecordingStubPIITagger(returns: [])
        let classifier = Classifier(pii: stub)
        let shortText = "a short name-free line"
        _ = classifier.classify(text: shortText, types: [PasteboardUTI.utf8PlainText])
        XCTAssertEqual(stub.lastLength, shortText.count, "a sub-cap clip is handed to the tagger unchanged")
    }

    // MARK: - Helpers

    private func makeCoordinator(store: ClipStoring, classifier: ClassifierProtocol,
                                 settings: AppSettings = .default) -> CaptureCoordinator {
        CaptureCoordinator(
            settings: settings,
            store: store,
            classifier: classifier,
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        )
    }

    private func plainTextSnapshot(_ text: String) -> FakePasteboard {
        FakePasteboard(types: [PasteboardUTI.utf8PlainText],
                       data: [PasteboardUTI.utf8PlainText: Data(text.utf8)])
    }
}

// MARK: - Fakes

/// A deterministic `PIITagging` that returns a fixed label set for any input. The
/// headless analogue of `ScreenRecordingDetector`'s canned window data: it removes
/// the OS model so the stage's ordering/rule logic is tested in isolation.
private struct StubPIITagger: PIITagging {
    let returns: Set<ClassifierLabel>
    func labels(in text: String) -> Set<ClassifierLabel> { returns }
}

/// Like `StubPIITagger` but records whether it was called and the length of the text
/// it was handed, so a test can prove the PII stage (a) does not run after an earlier
/// stage returns, and (b) caps its input to 8 KB. `@unchecked Sendable` + `NSLock`
/// because `PIITagging` is `Sendable` and `labels(in:)` is non-mutating (the
/// `SkipRecorder` pattern from `TestSupport.swift`).
private final class RecordingStubPIITagger: PIITagging, @unchecked Sendable {
    private let returns: Set<ClassifierLabel>
    private let lock = NSLock()
    private var _callCount = 0
    private var _lastLength: Int?

    init(returns: Set<ClassifierLabel>) { self.returns = returns }

    func labels(in text: String) -> Set<ClassifierLabel> {
        lock.lock(); defer { lock.unlock() }
        _callCount += 1
        _lastLength = text.count
        return returns
    }

    var callCount: Int { lock.lock(); defer { lock.unlock() }; return _callCount }
    var lastLength: Int? { lock.lock(); defer { lock.unlock() }; return _lastLength }
}

/// A classifier that yields ONE outcome carrying both a credential and a PII label,
/// so the `.personalInfo` derivation's credential-precedence branch is tested directly
/// (not just via FormatMatcher's early return).
private struct BothLabelsClassifier: ClassifierProtocol {
    func classify(text: String?, types: [String]) -> ClassificationOutcome {
        ClassificationOutcome(labels: [.apiKey, .personName], rule: .tag, reason: "test:both")
    }
}

/// Minimal pasteboard snapshot for the capture-path PII tests. (The richer
/// `FakePasteboard` in `CaptureCoordinatorTests` is `private` to that file.)
private final class FakePasteboard: PasteboardSnapshotting, @unchecked Sendable {
    let changeCount: Int = 1
    private let _types: [String]
    private let _data: [String: Data]
    let pasteboardAccess: PasteboardAccess = .unknown

    init(types: [String], data: [String: Data]) {
        self._types = types
        self._data = data
    }

    func types() -> [String] { _types }
    func data(forType type: String) -> Data? { _data[type] }
    func string(forType type: String) -> String? { _data[type].flatMap { String(data: $0, encoding: .utf8) } }
}

/// Records the inserted item's fields the PII tests assert on (primary type, expiry).
private actor FakeStore: ClipStoring {
    private(set) var insertedCount = 0
    private(set) var lastPrimaryType: PrimaryType?
    private(set) var lastExpiresAt: Date??
    private var lastHash: Data?

    func insert(_ item: ClipItem) async throws {
        insertedCount += 1
        lastPrimaryType = item.primaryType
        lastExpiresAt = item.expiresAt
        lastHash = item.contentHash
    }
    func recentHash() async -> Data? { lastHash }
    func touchLastSeen(hash: Data, charCount: Int?, maskHead: String?, maskTail: String?) async throws {}
    func enforceCapacity(maxItems: Int) async throws -> [UUID] { [] }
    func purgeExpired(now: Date) async throws -> [UUID] { [] }
    func attachOCRText(itemID: UUID, text: String, now: Date) async throws -> Bool { true }
}
#endif
