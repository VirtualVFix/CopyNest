// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation

/// The decrypted payload to place on the pasteboard for a paste. Built by
/// `HistoryQuery.pasteRequest(for:)` from a row's sealed content. Carries the
/// secrecy flag so the coordinator can mark a re-placed credential concealed.
/// Ungated (no AppKit) so `HistoryQuery` in CopyNestCore can return it.
public struct PasteRequest: Sendable {
    public struct Format: Sendable {
        public let uti: String
        public let data: Data
        public init(uti: String, data: Data) {
            self.uti = uti
            self.data = data
        }
    }

    public let formats: [Format]
    public let plainText: String?
    /// True for credential / redacted / secret-shaped items. When set, the write
    /// stamps `org.nspasteboard.ConcealedType` so other clipboard managers and our
    /// own poller skip the re-placed plaintext (CLAUDE.md §6).
    public let concealed: Bool
    public let sourceBundleID: String?

    public init(formats: [Format], plainText: String?, concealed: Bool, sourceBundleID: String?) {
        self.formats = formats
        self.plainText = plainText
        self.concealed = concealed
        self.sourceBundleID = sourceBundleID
    }
}

#if canImport(AppKit)
import AppKit

@MainActor
public final class PasteCoordinator {
    public enum Mode: Sendable {
        case fullFormats
        case plainTextOnly
    }

    private let pasteboard: NSPasteboard
    private let frontmost: () -> NSRunningApplication?
    /// fix-13 D5: fired BEFORE the synchronous pasteboard write, pairing with `onPasteboardWrite`
    /// as the confirm after it. Closes the self-write race: the poller registers intent here
    /// (refusing to tick) before the write, rather than only after it.
    private let onBeforePasteboardWrite: () async -> Void
    private let onPasteboardWrite: (Int) async -> Void
    private let accessibilityGranted: () -> Bool
    private let sendKeystroke: @MainActor () -> AutoPasteResult
    /// Internal getter (private setter) so the paste-targeting tests can assert which app
    /// was remembered without a live workspace.
    private(set) var capturedActiveApp: NSRunningApplication?

    /// fix-09 S2: fired just before the synthesized ⌘V, and ONLY when a keystroke will
    /// actually be sent (auto-paste on AND the Accessibility grant present). The app hides
    /// the history panel here: it is a nonactivating KEY window, so a keystroke posted while
    /// it is up lands in the panel (system beep), never the target app. Not fired on
    /// `.disabled`/`.notPermitted`, so the panel stays open for the Accessibility hint.
    public var onBeforeKeystroke: (() -> Void)?

    /// The display name of the remembered paste target, for the metadata-only paste log line
    /// (feature-16). nil before any target is remembered. Never the pasted content, just the app.
    public var targetAppDisplayName: String? { capturedActiveApp?.localizedName }

    /// `pasteboard` and `frontmost` are injectable so tests can assert against a private
    /// pasteboard and a stubbed frontmost app instead of mutating the user's real clipboard
    /// or depending on the live workspace. `onPasteboardWrite` reports the changeCount our
    /// own write produced so the poller can skip re-capturing it (default no-op for tests).
    /// `accessibilityGranted` and `sendKeystroke` are the fix-09 S2 seams: tests pin the
    /// hide-before-keystroke ordering without posting a real ⌘V into the test runner.
    public init(
        pasteboard: NSPasteboard = .general,
        frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
        onBeforePasteboardWrite: @escaping () async -> Void = {},
        onPasteboardWrite: @escaping (Int) async -> Void = { _ in },
        accessibilityGranted: @escaping () -> Bool = { AccessibilityPermission.isGranted },
        sendKeystroke: @escaping @MainActor () -> AutoPasteResult = { AutoPaster.sendCommandV() }
    ) {
        self.pasteboard = pasteboard
        self.frontmost = frontmost
        self.onBeforePasteboardWrite = onBeforePasteboardWrite
        self.onPasteboardWrite = onPasteboardWrite
        self.accessibilityGranted = accessibilityGranted
        self.sendKeystroke = sendKeystroke
    }

    /// Snapshot the app to paste back into. Ignore ourselves: when CopyNest is frontmost
    /// (e.g. the Settings window is up) re-remembering would clobber the real target with
    /// our own process, so a later ⌘V would fire into CopyNest. Keeping the previous target
    /// is the safe choice.
    public func rememberActiveApp() {
        guard let app = frontmost(),
              app.processIdentifier != ProcessInfo.processInfo.processIdentifier
        else { return }
        capturedActiveApp = app
    }

    public func paste(_ request: PasteRequest, mode: Mode, autoPasteEnabled: Bool) async -> AutoPasteResult {
        // fix-13 D5: register the self-write BEFORE the synchronous pasteboard write, so a poll
        // tick can never land in the gap between the write and the (former) after-write-only
        // registration.
        await onBeforePasteboardWrite()
        let writtenChangeCount = writeToPasteboard(request, mode: mode)
        // Confirm the changeCount our write produced, BEFORE the keystroke, so our own re-place
        // isn't re-captured as a new top row (it would otherwise dedupe only against the most
        // recent item, so a pasted OLDER clip reappears as a duplicate).
        await onPasteboardWrite(writtenChangeCount)
        guard autoPasteEnabled else { return .disabled }
        // The grant is checked BEFORE the hide hook: on .notPermitted the panel must stay
        // open to show the Accessibility hint, so nothing may be hidden or activated first.
        guard accessibilityGranted() else { return .notPermitted }
        // fix-09 S2: release the panel BEFORE the keystroke. The nonactivating panel holds
        // key focus without activating CopyNest, so a ⌘V posted while it is up lands in the
        // panel (system beep), never the target app.
        onBeforeKeystroke?()
        await restoreActiveApp()
        try? await Task.sleep(nanoseconds: 60_000_000) // 60 ms: let focus settle (§4.5).
        return sendKeystroke()
    }

    /// Copy-without-pasting (ui-07): place the request on the pasteboard with the same
    /// markers as a paste (ConcealedType for secrets, org.nspasteboard.source) and the
    /// same poller skip, but with NO app re-activation and NO synthesized ⌘V. The
    /// structural difference from paste(...) IS the feature; keep this method free of
    /// AutoPaster forever.
    public func copyToClipboard(_ request: PasteRequest) async {
        await onBeforePasteboardWrite()
        let writtenChangeCount = writeToPasteboard(request, mode: .fullFormats)
        await onPasteboardWrite(writtenChangeCount)
    }

    /// Writes the request to the pasteboard and returns the resulting `changeCount` (the
    /// value the poller will observe), so a caller can mark it as a self-write to skip.
    @discardableResult
    func writeToPasteboard(_ request: PasteRequest, mode: Mode) -> Int {
        pasteboard.clearContents()

        switch mode {
        case .plainTextOnly:
            if let plainText = request.plainText {
                pasteboard.setString(plainText, forType: .string)
            }
        case .fullFormats:
            for format in request.formats {
                pasteboard.setData(format.data, forType: NSPasteboard.PasteboardType(format.uti))
            }
        }

        // Re-placing a secret: mark it concealed so other managers and our poller skip
        // it; the marker's presence is what matters, not its value (nspasteboard.org).
        if request.concealed {
            pasteboard.setData(Data([0]), forType: NSPasteboard.PasteboardType(PasteboardMarker.concealed.rawValue))
        }
        // Attribute the originating app per the nspasteboard.org `source` convention.
        if let source = request.sourceBundleID {
            pasteboard.setString(source, forType: NSPasteboard.PasteboardType(PasteboardMarker.source.rawValue))
        }
        return pasteboard.changeCount
    }

    private func restoreActiveApp() async {
        guard let app = capturedActiveApp, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        app.activate(options: [])
    }
}
#endif
