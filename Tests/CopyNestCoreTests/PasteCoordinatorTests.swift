// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import XCTest
import AppKit
@testable import CopyNestCore

/// PasteCoordinator writes to an injected private pasteboard, so these assert the
/// re-place behavior without touching the user's real clipboard. The security point:
/// a concealed request must stamp the ConcealedType marker so the re-placed secret is
/// not re-captured by other managers or our own poller (CLAUDE.md §6).
@MainActor
final class PasteCoordinatorTests: XCTestCase {
    private func makePasteboard() -> NSPasteboard {
        let pb = NSPasteboard(name: NSPasteboard.Name("copynest-test-\(UUID().uuidString)"))
        pb.clearContents()
        addTeardownBlock { pb.releaseGlobally() }
        return pb
    }

    private func request(
        formats: [PasteRequest.Format],
        plainText: String?,
        concealed: Bool,
        sourceBundleID: String? = nil
    ) -> PasteRequest {
        PasteRequest(formats: formats, plainText: plainText, concealed: concealed, sourceBundleID: sourceBundleID)
    }

    func testFullFormatsWritesEachUTI() {
        let pb = makePasteboard()
        PasteCoordinator(pasteboard: pb).writeToPasteboard(
            request(
                formats: [
                    .init(uti: PasteboardUTI.utf8PlainText, data: Data("hello".utf8)),
                    .init(uti: PasteboardUTI.rtf, data: Data("rtf-bytes".utf8))
                ],
                plainText: "hello",
                concealed: false
            ),
            mode: .fullFormats
        )
        XCTAssertEqual(pb.data(forType: .init(PasteboardUTI.utf8PlainText)), Data("hello".utf8))
        XCTAssertEqual(pb.data(forType: .init(PasteboardUTI.rtf)), Data("rtf-bytes".utf8))
    }

    func testPlainTextOnlyWritesStringAndDropsRichFormats() {
        let pb = makePasteboard()
        // rtf is the "rich" format that must be dropped; .string IS public.utf8-plain-text,
        // so the plain text legitimately lands under that UTI.
        PasteCoordinator(pasteboard: pb).writeToPasteboard(
            request(
                formats: [.init(uti: PasteboardUTI.rtf, data: Data("rtf".utf8))],
                plainText: "just text",
                concealed: false
            ),
            mode: .plainTextOnly
        )
        XCTAssertEqual(pb.string(forType: .string), "just text")
        XCTAssertNil(pb.data(forType: .init(PasteboardUTI.rtf)), "plain-text mode must not write rich formats")
    }

    func testConcealedRequestStampsConcealedMarker() {
        let pb = makePasteboard()
        PasteCoordinator(pasteboard: pb).writeToPasteboard(
            request(
                formats: [.init(uti: PasteboardUTI.utf8PlainText, data: Data("secret".utf8))],
                plainText: "secret",
                concealed: true
            ),
            mode: .fullFormats
        )
        let concealed = NSPasteboard.PasteboardType(PasteboardMarker.concealed.rawValue)
        XCTAssertEqual(pb.types?.contains(concealed), true, "a re-placed secret must carry ConcealedType")
    }

    func testNonConcealedRequestDoesNotStampMarker() {
        let pb = makePasteboard()
        PasteCoordinator(pasteboard: pb).writeToPasteboard(
            request(
                formats: [.init(uti: PasteboardUTI.utf8PlainText, data: Data("public".utf8))],
                plainText: "public",
                concealed: false
            ),
            mode: .fullFormats
        )
        let concealed = NSPasteboard.PasteboardType(PasteboardMarker.concealed.rawValue)
        XCTAssertEqual(pb.types?.contains(concealed), false)
    }

    func testSourceMarkerWrittenWhenPresent() {
        let pb = makePasteboard()
        PasteCoordinator(pasteboard: pb).writeToPasteboard(
            request(
                formats: [.init(uti: PasteboardUTI.utf8PlainText, data: Data("x".utf8))],
                plainText: "x",
                concealed: false,
                sourceBundleID: "com.example.app"
            ),
            mode: .fullFormats
        )
        let source = NSPasteboard.PasteboardType(PasteboardMarker.source.rawValue)
        XCTAssertEqual(pb.string(forType: source), "com.example.app")
    }

    // MARK: - Paste targeting (which app receives the synthesized ⌘V)

    /// Any running app other than this test process, to stand in for the app the user was
    /// in before opening the panel. Skips on the rare environment with no other app.
    private func someOtherApp() throws -> NSRunningApplication {
        let ownPID = ProcessInfo.processInfo.processIdentifier
        guard let other = NSWorkspace.shared.runningApplications.first(where: { $0.processIdentifier != ownPID })
        else { throw XCTSkip("no other running app to stand in for a paste target") }
        return other
    }

    func testRemembersFrontmostApp() throws {
        let other = try someOtherApp()
        let coordinator = PasteCoordinator(pasteboard: makePasteboard(), frontmost: { other })
        coordinator.rememberActiveApp()
        XCTAssertEqual(coordinator.capturedActiveApp?.processIdentifier, other.processIdentifier)
    }

    func testOwnProcessFrontmostDoesNotClobberPreviousTarget() throws {
        let other = try someOtherApp()
        var current: NSRunningApplication? = other
        let coordinator = PasteCoordinator(pasteboard: makePasteboard(), frontmost: { current })
        coordinator.rememberActiveApp()                 // user was in `other`
        current = .current                              // CopyNest itself is now frontmost (Settings up)
        coordinator.rememberActiveApp()
        XCTAssertEqual(coordinator.capturedActiveApp?.processIdentifier, other.processIdentifier,
                       "remembering ourselves would send the next ⌘V into CopyNest")
    }

    func testNilFrontmostKeepsPreviousTarget() throws {
        let other = try someOtherApp()
        var current: NSRunningApplication? = other
        let coordinator = PasteCoordinator(pasteboard: makePasteboard(), frontmost: { current })
        coordinator.rememberActiveApp()
        current = nil
        coordinator.rememberActiveApp()
        XCTAssertEqual(coordinator.capturedActiveApp?.processIdentifier, other.processIdentifier)
    }

    // MARK: - ui-07: copyToClipboard (place without pasting)

    /// Thread-safe box for the `onPasteboardWrite(_:) async` callback. The closure type is
    /// not isolated, so the recorded changeCount is read back after the `await` completes
    /// (the SkipRecorder pattern, narrowed to an Int).
    private final class ChangeCountRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [Int] = []
        func record(_ value: Int) { lock.lock(); defer { lock.unlock() }; storage.append(value) }
        var values: [Int] { lock.lock(); defer { lock.unlock() }; return storage }
    }

    // 1. copyToClipboard writes the full formats and stamps the source marker, exactly
    // like a paste write (it shares writeToPasteboard), with no ⌘V.
    func testCopyToClipboardWritesFormatsAndSourceMarker() async {
        let pb = makePasteboard()
        await PasteCoordinator(pasteboard: pb).copyToClipboard(
            request(
                formats: [
                    .init(uti: PasteboardUTI.utf8PlainText, data: Data("hello".utf8)),
                    .init(uti: PasteboardUTI.rtf, data: Data("rtf-bytes".utf8))
                ],
                plainText: "hello",
                concealed: false,
                sourceBundleID: "com.example.app"
            )
        )
        XCTAssertEqual(pb.data(forType: .init(PasteboardUTI.utf8PlainText)), Data("hello".utf8))
        XCTAssertEqual(pb.data(forType: .init(PasteboardUTI.rtf)), Data("rtf-bytes".utf8), "full formats land")
        let source = NSPasteboard.PasteboardType(PasteboardMarker.source.rawValue)
        XCTAssertEqual(pb.string(forType: source), "com.example.app", "org.nspasteboard.source is set")
    }

    // 2. A concealed copy stamps ConcealedType, so other managers AND our own poller skip
    // the re-placed secret (the CLAUDE.md §6 marker; same assertion shape as the paste test).
    func testCopyToClipboardStampsConcealedForSecret() async {
        let pb = makePasteboard()
        await PasteCoordinator(pasteboard: pb).copyToClipboard(
            request(
                formats: [.init(uti: PasteboardUTI.utf8PlainText, data: Data("secret".utf8))],
                plainText: "secret",
                concealed: true
            )
        )
        let concealed = NSPasteboard.PasteboardType(PasteboardMarker.concealed.rawValue)
        XCTAssertEqual(pb.types?.contains(concealed), true, "a copied secret must carry ConcealedType")
    }

    // 3. copyToClipboard reports the written changeCount to the poller so our own write is
    // not re-captured as a fresh top row (the self-recapture skip). That it never activates
    // an app or synthesizes ⌘V is structural (the method body contains neither) and is
    // review-verified: there is no AutoPaster/capturedActiveApp touch here to assert against.
    func testCopyToClipboardReportsChangeCountToPoller() async {
        let pb = makePasteboard()
        let recorder = ChangeCountRecorder()
        let coordinator = PasteCoordinator(pasteboard: pb, onPasteboardWrite: { recorder.record($0) })
        await coordinator.copyToClipboard(
            request(
                formats: [.init(uti: PasteboardUTI.utf8PlainText, data: Data("x".utf8))],
                plainText: "x",
                concealed: false
            )
        )
        XCTAssertEqual(recorder.values.count, 1, "the poller is told exactly once")
        XCTAssertEqual(recorder.values.first, pb.changeCount,
                       "the reported changeCount matches the write, so the self-write is skipped")
    }
}
#endif
