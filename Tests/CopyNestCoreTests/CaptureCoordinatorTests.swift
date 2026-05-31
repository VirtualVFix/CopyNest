// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import CryptoKit
@testable import CopyNestCore

final class CaptureCoordinatorTests: XCTestCase {
    func testConcealedMarkerSkippedWithoutRead() async {
        let snapshot = FakePasteboard(changeCount: 1,
                                      types: [PasteboardMarker.concealed.rawValue, PasteboardUTI.utf8PlainText],
                                      data: [PasteboardUTI.utf8PlainText: Data("super-secret".utf8)])
        let store = FakeStore()
        let skipped = SkipRecorder()
        let coordinator = CaptureCoordinator(
            settings: .default,
            store: store,
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID()),
            onSkip: { reason, _ in skipped.record(reason) }
        )
        await coordinator.handle(snapshot: snapshot, sourceBundleID: nil, sourceAppName: nil)
        XCTAssertEqual(skipped.last, .concealedMarker)
        let inserted = await store.insertedCount
        XCTAssertEqual(inserted, 0)
    }

    func testDeniedSourceSkipped() async {
        let snapshot = FakePasteboard(changeCount: 1,
                                      types: [PasteboardUTI.utf8PlainText],
                                      data: [PasteboardUTI.utf8PlainText: Data("hello".utf8)])
        let skipped = SkipRecorder()
        let coordinator = CaptureCoordinator(
            settings: .default,
            store: FakeStore(),
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID()),
            onSkip: { reason, _ in skipped.record(reason) }
        )
        await coordinator.handle(snapshot: snapshot,
                                 sourceBundleID: "com.bitwarden.desktop",
                                 sourceAppName: "Bitwarden")
        XCTAssertEqual(skipped.last, .deniedSource)
    }

    func testNormalTextIsStored() async {
        let snapshot = FakePasteboard(changeCount: 1,
                                      types: [PasteboardUTI.utf8PlainText],
                                      data: [PasteboardUTI.utf8PlainText: Data("just text".utf8)])
        let store = FakeStore()
        let coordinator = CaptureCoordinator(
            settings: .default,
            store: store,
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        )
        await coordinator.handle(snapshot: snapshot, sourceBundleID: nil, sourceAppName: nil)
        let inserted = await store.insertedCount
        XCTAssertEqual(inserted, 1)
    }
}

private final class FakePasteboard: PasteboardSnapshotting, @unchecked Sendable {
    let changeCount: Int
    let _types: [String]
    let _data: [String: Data]

    init(changeCount: Int, types: [String], data: [String: Data]) {
        self.changeCount = changeCount
        self._types = types
        self._data = data
    }

    func types() -> [String] { _types }
    func data(forType type: String) -> Data? { _data[type] }
    func string(forType type: String) -> String? { _data[type].flatMap { String(data: $0, encoding: .utf8) } }
}

private actor FakeStore: ClipStoring {
    private(set) var insertedCount: Int = 0
    private var lastHash: Data?

    func insert(_ item: ClipItem) async throws {
        insertedCount += 1
        lastHash = item.contentHash
    }
    func recentHash() async -> Data? { lastHash }
    func touchLastSeen(hash: Data) async throws {}
    func enforceCapacity(maxItems: Int) async throws {}
}
#endif
