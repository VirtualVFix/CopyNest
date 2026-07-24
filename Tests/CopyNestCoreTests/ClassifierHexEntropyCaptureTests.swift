// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import CryptoKit
@testable import CopyNestCore

/// Fix-18 end-to-end: prove the classifier's new hex-secret rule reaches STORAGE
/// behavior, not just the classifier's return value. A captured single-case 64-hex
/// clipboard token must take the credential-shaped path through `CaptureCoordinator`:
/// filed under `.credential` (masked preview), masked head/tail fragments stored, kept
/// OUT of the search index, and given the short credential TTL rather than the 7-day
/// .text TTL. Mirrors how `ClassifierPIITests.testCredentialShapeFilesUnderCredentialNotPersonalInfo`
/// asserts the credential path, extended to the mask/index/TTL signals the classifier
/// change is supposed to drive. Uses the REAL `Classifier` (PII off for determinism) so
/// the hexSecretMatch rule actually fires here.
final class ClassifierHexEntropyCaptureTests: XCTestCase {
    // sha256("test"), lowercase, single-case 64-hex: no format hit, entropy ~3.79 < 4.0,
    // so only the fix-18 hex rule can flip it to credential-shaped.
    private static let hex64 = "9f86d081884c7d659a2feaa0c55ad015a3bf4f1b2b0b822cd15d6c15b0f00a08"

    func testCapturedSixtyFourHexTakesCredentialShapedStoragePath() async throws {
        let store = FakeStore()
        let index = FakeSearchIndex()
        // .showEnds so the secret-shaped fragment-storage path actually runs and stores a
        // head/tail pair; the app default is .hideAll, which by design stores NO fragments
        // (the row is masked by hiding everything), so it would not exercise this path.
        var settings = AppSettings.default
        settings.secretMaskStyle = .showEnds
        let coordinator = CaptureCoordinator(
            settings: settings,
            store: store,
            classifier: Classifier(pii: NoopTagger()),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID()),
            indexer: index
        )
        let before = Date()
        await coordinator.handle(
            snapshot: FakePasteboard(text: Self.hex64),
            sourceBundleID: nil,
            sourceAppName: nil
        )
        let after = Date()

        let inserted = await store.insertedCount
        XCTAssertEqual(inserted, 1, "the hex token is captured and stored")

        guard let item = await store.lastItem else { return XCTFail("nothing was stored") }

        XCTAssertEqual(item.primaryType, .credential,
                       "a 64-hex token files under .credential (drives masked preview + not-indexed)")
        // Masked fragments are written ONLY for secret-shaped rows (feature-17): under .showEnds
        // the coordinator stores head4 + tail4, proving the row renders masked (a peek at the
        // ends) rather than as previewable plaintext. The 56 middle characters never leave the row.
        XCTAssertEqual(item.maskHead, String(Self.hex64.prefix(4)), "stored masked head is the first 4 chars")
        XCTAssertEqual(item.maskTail, String(Self.hex64.suffix(4)), "stored masked tail is the last 4 chars")

        // Not indexed: a secret must never enter the searchable index.
        let addedIDs = await index.addedIDs
        XCTAssertFalse(addedIDs.contains(item.id), "a credential-shaped hex row is not added to the search index")
        XCTAssertTrue(addedIDs.isEmpty, "no row from this capture reaches the index")

        // Short credential TTL, not the .text TTL: the expiry follows categoryTTLs[.credential].
        guard let credentialTTL = settings.categoryTTLs[.credential]?.ttl() else {
            return XCTFail("test settings must define a credential TTL to pin the short-TTL path")
        }
        guard let expiry = item.expiresAt else {
            return XCTFail("a credential-shaped row must carry a short TTL, not a never-expiry")
        }
        XCTAssertEqual(expiry.timeIntervalSince(before), credentialTTL,
                       accuracy: after.timeIntervalSince(before) + 1,
                       "the row expires under the credential category TTL, not the 7-day .text TTL")
    }
}

// MARK: - Fakes (file-private; the richer ones in CaptureCoordinatorTests are private to that file)

private struct NoopTagger: PIITagging {
    func labels(in text: String) -> Set<ClassifierLabel> { [] }
}

private final class FakePasteboard: PasteboardSnapshotting, @unchecked Sendable {
    let changeCount: Int = 1
    let pasteboardAccess: PasteboardAccess = .unknown
    private let text: String
    init(text: String) { self.text = text }
    func types() -> [String] { [PasteboardUTI.utf8PlainText] }
    func data(forType type: String) -> Data? {
        type == PasteboardUTI.utf8PlainText ? Data(text.utf8) : nil
    }
    func string(forType type: String) -> String? {
        type == PasteboardUTI.utf8PlainText ? text : nil
    }
}

private actor FakeStore: ClipStoring {
    private(set) var insertedCount = 0
    private(set) var lastItem: ClipItem?

    func insertOrBump(_ item: ClipItem, now: Date) async throws -> InsertOutcome {
        insertedCount += 1
        lastItem = item
        return .inserted(purgedExpiredTwin: nil)
    }
    func enforceCapacity(maxItems: Int) async throws -> [UUID] { [] }
    func purgeExpired(now: Date) async throws -> [UUID] { [] }
    func attachOCRText(itemID: UUID, text: String, now: Date) async throws -> Bool { true }
}

private actor FakeSearchIndex: SearchIndexing {
    private(set) var addedIDs: [UUID] = []
    func add(id: UUID, text: String) async { addedIDs.append(id) }
    func remove(ids: [UUID]) async {}
    func matchingIDs(for needle: String) async -> Set<UUID>? { nil }
}
#endif
