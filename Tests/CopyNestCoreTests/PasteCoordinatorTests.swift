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
        // A headless test session can hand out NSRunningApplication.current with pid -1
        // (not registered with the window server), which breaks this test's "we are
        // frontmost" stand-in, not the production guard (it compares the REAL ProcessInfo
        // pid). Skip rather than flap; same escape as someOtherApp().
        guard NSRunningApplication.current.processIdentifier == ProcessInfo.processInfo.processIdentifier else {
            throw XCTSkip("NSRunningApplication.current is not this process in this session")
        }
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

    // fix-13 D5/D7.6: onBeforePasteboardWrite (the poller's begin-self-write registration) must
    // fire BEFORE the confirmed changeCount is reported, not after -- proves the seams are wired
    // in the order that closes the self-write race, not just that both fire.
    //
    // Recording only "begin"/"write" labels is vacuous: it never observes the actual pasteboard
    // write, so a regression that reorders the write to happen BEFORE `onBeforePasteboardWrite`
    // (reopening the exact actor-hop race fix-13 D5 closes) would still leave the label sequence
    // ["begin", "write"] unchanged. Instead, read the live pasteboard changeCount from inside the
    // begin closure and assert it still matches the pre-write count: proof the write had not yet
    // landed when begin fired, not just that begin was called before onPasteboardWrite.
    func testOnBeforePasteboardWriteFiresBeforeTheReportedChangeCount() async {
        let pb = makePasteboard()
        let preWriteChangeCount = pb.changeCount
        let events = EventRecorder()
        let coordinator = PasteCoordinator(
            pasteboard: pb,
            onBeforePasteboardWrite: { events.note("begin@\(pb.changeCount)") },
            onPasteboardWrite: { _ in events.note("write") }
        )
        await coordinator.copyToClipboard(
            request(
                formats: [.init(uti: PasteboardUTI.utf8PlainText, data: Data("x".utf8))],
                plainText: "x",
                concealed: false
            )
        )
        XCTAssertEqual(
            events.events,
            ["begin@\(preWriteChangeCount)", "write"],
            "begin must fire while the pasteboard changeCount is still the pre-write value, proving the write had not landed yet"
        )
    }

    // MARK: - fix-09 S2: hide-before-keystroke ordering

    /// Thread-safe event recorder shared by the three delivery closures (the ChangeCountRecorder
    /// pattern, widened to strings): `onPasteboardWrite` is a non-isolated async closure, the
    /// other two are MainActor, so the lock covers every context.
    private final class EventRecorder: @unchecked Sendable {
        private let lock = NSLock()
        private var storage: [String] = []
        func note(_ event: String) { lock.lock(); defer { lock.unlock() }; storage.append(event) }
        var events: [String] { lock.lock(); defer { lock.unlock() }; return storage }
    }

    private func orderedCoordinator(
        pasteboard: NSPasteboard,
        events: EventRecorder,
        granted: Bool
    ) -> PasteCoordinator {
        let coordinator = PasteCoordinator(
            pasteboard: pasteboard,
            onBeforePasteboardWrite: { events.note("begin") },
            onPasteboardWrite: { _ in events.note("write") },
            accessibilityGranted: { granted },
            sendKeystroke: { events.note("keystroke"); return .posted }
        )
        coordinator.onBeforeKeystroke = { events.note("hide") }
        return coordinator
    }

    // 4. THE S2 regression pin: the panel-hide hook fires after the clipboard write and BEFORE
    // the synthesized ⌘V. The history panel is a nonactivating KEY window; a keystroke posted
    // while it is still up lands in the panel (system beep), never the target app. fix-13 D5:
    // "begin" (the poller's self-write registration) must precede everything else, including the
    // write itself -- the property that closes the self-write race.
    func testAutoPasteFiresHideHookBeforeKeystroke() async {
        let pb = makePasteboard()
        let events = EventRecorder()
        let coordinator = orderedCoordinator(pasteboard: pb, events: events, granted: true)

        let result = await coordinator.paste(
            request(formats: [.init(uti: PasteboardUTI.utf8PlainText, data: Data("clip".utf8))],
                    plainText: "clip", concealed: false),
            mode: .fullFormats,
            autoPasteEnabled: true
        )

        XCTAssertEqual(result, .posted)
        XCTAssertEqual(events.events, ["begin", "write", "hide", "keystroke"],
                       "begin precedes the write, hide is released after the write and before the ⌘V")
    }

    // 5. Missing Accessibility grant: checked UPFRONT, so the hide hook never fires (the panel
    // must stay open to show the hint), no keystroke is attempted, the result is .notPermitted,
    // and the clipboard is still written (the user can ⌘V manually). "begin" still fires: the
    // self-write registration is unconditional, ahead of the grant check.
    func testMissingGrantSkipsHideAndKeystrokeButWritesClipboard() async {
        let pb = makePasteboard()
        let events = EventRecorder()
        let coordinator = orderedCoordinator(pasteboard: pb, events: events, granted: false)

        let result = await coordinator.paste(
            request(formats: [], plainText: "clip", concealed: false),
            mode: .plainTextOnly,
            autoPasteEnabled: true
        )

        XCTAssertEqual(result, .notPermitted)
        XCTAssertEqual(events.events, ["begin", "write"],
                       "no hide (the panel stays open for the Accessibility hint) and no keystroke attempt")
        XCTAssertEqual(pb.string(forType: .string), "clip", "the clipboard is written regardless")
    }

    // 5b. The hook is optional: a coordinator with no onBeforeKeystroke wired (the default,
    // and every non-app caller) still posts the keystroke -- pre-hook behavior unchanged.
    func testNilHideHookStillPostsKeystroke() async {
        let pb = makePasteboard()
        let events = EventRecorder()
        let coordinator = PasteCoordinator(
            pasteboard: pb,
            onPasteboardWrite: { _ in events.note("write") },
            accessibilityGranted: { true },
            sendKeystroke: { events.note("keystroke"); return .posted }
        )

        let result = await coordinator.paste(
            request(formats: [], plainText: "clip", concealed: false),
            mode: .plainTextOnly,
            autoPasteEnabled: true
        )

        XCTAssertEqual(result, .posted)
        XCTAssertEqual(events.events, ["write", "keystroke"], "an unwired hook is skipped, not fatal")
    }

    // 6. Auto-paste off: no hide hook, no keystroke, .disabled, clipboard written. The panel's
    // close on this path stays with the app's post-result handling, unchanged.
    func testDisabledAutoPasteNeverFiresHideHook() async {
        let pb = makePasteboard()
        let events = EventRecorder()
        let coordinator = orderedCoordinator(pasteboard: pb, events: events, granted: true)

        let result = await coordinator.paste(
            request(formats: [], plainText: "clip", concealed: false),
            mode: .plainTextOnly,
            autoPasteEnabled: false
        )

        XCTAssertEqual(result, .disabled)
        XCTAssertEqual(events.events, ["begin", "write"], "no keystroke path is entered at all")
        XCTAssertEqual(pb.string(forType: .string), "clip", "the clipboard is written regardless")
    }
}
#endif
