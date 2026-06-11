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
}
#endif
