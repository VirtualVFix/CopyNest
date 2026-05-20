#if canImport(AppKit)
import XCTest
import CryptoKit
@testable import CopyNestCore

final class ScreenshotWatcherTests: XCTestCase {
    func testUTIMapping() {
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "png"), "public.png")
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "PNG"), "public.png")
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "jpg"), "public.jpeg")
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "jpeg"), "public.jpeg")
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "heic"), "public.heic")
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "tiff"), "public.tiff")
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "gif"), "com.compuserve.gif")
        XCTAssertEqual(ScreenshotWatcher.uti(forExtension: "bmp"), "public.image")
    }

    func testImageExtensionsCoverCommonScreenshotters() {
        XCTAssertTrue(ScreenshotWatcher.imageExtensions.contains("png"))
        XCTAssertTrue(ScreenshotWatcher.imageExtensions.contains("jpg"))
        XCTAssertTrue(ScreenshotWatcher.imageExtensions.contains("heic"))
        XCTAssertTrue(ScreenshotWatcher.imageExtensions.contains("tiff"))
    }

    func testInMemorySnapshotPresentsPayloadByUTI() {
        let bytes = Data([0x89, 0x50, 0x4E, 0x47]) // PNG magic prefix
        let snapshot = InMemoryPasteboardSnapshot(changeCount: 42, payload: ["public.png": bytes])
        XCTAssertEqual(snapshot.changeCount, 42)
        XCTAssertEqual(snapshot.types(), ["public.png"])
        XCTAssertEqual(snapshot.data(forType: "public.png"), bytes)
        XCTAssertNil(snapshot.data(forType: "public.jpeg"))
    }

    func testCoordinatorIngestsInMemorySnapshotAsImage() async {
        let pngBytes = makeFakePNG(byteCount: 4096)
        let snapshot = InMemoryPasteboardSnapshot(changeCount: 1, payload: ["public.png": pngBytes])

        let store = FakeStore()
        let coordinator = CaptureCoordinator(
            settings: .default,
            store: store,
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID())
        )
        await coordinator.handle(
            snapshot: snapshot,
            sourceBundleID: ScreenshotWatcher.bundleIDForSystemScreencapture,
            sourceAppName: "Screenshot"
        )
        let inserted = await store.captured
        XCTAssertEqual(inserted.count, 1)
        XCTAssertEqual(inserted.first?.primaryType, .image)
        XCTAssertEqual(inserted.first?.sourceBundleID, ScreenshotWatcher.bundleIDForSystemScreencapture)
    }

    func testOversizedImageIsSkipped() async {
        let big = Data(repeating: 0xAB, count: 11 * 1024 * 1024) // 11 MB > 10 MB cap
        let snapshot = InMemoryPasteboardSnapshot(changeCount: 1, payload: ["public.png": big])

        var skipReason: CaptureCoordinator.SkipReason?
        let coordinator = CaptureCoordinator(
            settings: .default,
            store: FakeStore(),
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID()),
            onSkip: { reason, _ in skipReason = reason }
        )
        await coordinator.handle(
            snapshot: snapshot,
            sourceBundleID: ScreenshotWatcher.bundleIDForSystemScreencapture,
            sourceAppName: "Screenshot"
        )
        XCTAssertEqual(skipReason, .oversizedImage)
    }

    func testSameBytesViaPasteboardThenDiskAreDedupedByHash() async {
        let png = makeFakePNG(byteCount: 2048)
        let pasteboard = InMemoryPasteboardSnapshot(changeCount: 1, payload: ["public.png": png])
        let disk = InMemoryPasteboardSnapshot(changeCount: 2, payload: ["public.png": png])

        let store = FakeStore()
        var skips: [CaptureCoordinator.SkipReason] = []
        let coordinator = CaptureCoordinator(
            settings: .default,
            store: store,
            classifier: Classifier(),
            crypto: CryptoBox(key: SymmetricKey(size: .bits256), keyID: UUID()),
            onSkip: { reason, _ in skips.append(reason) }
        )
        await coordinator.handle(snapshot: pasteboard, sourceBundleID: nil, sourceAppName: nil)
        await coordinator.handle(snapshot: disk, sourceBundleID: ScreenshotWatcher.bundleIDForSystemScreencapture, sourceAppName: "Screenshot")

        let inserted = await store.captured
        XCTAssertEqual(inserted.count, 1, "second occurrence of identical bytes should be deduped")
        XCTAssertTrue(skips.contains(.duplicate))
    }

    func testSettingsRoundTripsWatchedFolders() throws {
        var settings = AppSettings.default
        let folder = WatchedFolder(displayName: "Desktop", bookmarkData: Data([0x1, 0x2, 0x3]), isSystemDefault: true)
        settings.screenshotAutoCaptureEnabled = true
        settings.watchedFolders = [folder]

        let encoded = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(AppSettings.self, from: encoded)

        XCTAssertTrue(decoded.screenshotAutoCaptureEnabled)
        XCTAssertEqual(decoded.watchedFolders.count, 1)
        XCTAssertEqual(decoded.watchedFolders.first?.displayName, "Desktop")
        XCTAssertTrue(decoded.watchedFolders.first?.isSystemDefault ?? false)
    }

    // MARK: - helpers

    private func makeFakePNG(byteCount: Int) -> Data {
        var bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        bytes.append(contentsOf: (0..<(byteCount - bytes.count)).map { UInt8($0 % 251) })
        return Data(bytes)
    }
}

private actor FakeStore: ClipStoring {
    private(set) var captured: [ClipItem] = []
    private var lastHash: Data?

    func insert(_ item: ClipItem) async throws {
        captured.append(item)
        lastHash = item.contentHash
    }
    func recentHash() async -> Data? { lastHash }
    func touchLastSeen(hash: Data) async throws {}
    func enforceCapacity(maxItems: Int) async throws {}
}
#endif
