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
    private let onPasteboardWrite: (Int) async -> Void
    /// Internal getter (private setter) so the paste-targeting tests can assert which app
    /// was remembered without a live workspace.
    private(set) var capturedActiveApp: NSRunningApplication?

    /// The display name of the remembered paste target, for the metadata-only paste log line
    /// (feature-16). nil before any target is remembered. Never the pasted content, just the app.
    public var targetAppDisplayName: String? { capturedActiveApp?.localizedName }

    /// `pasteboard` and `frontmost` are injectable so tests can assert against a private
    /// pasteboard and a stubbed frontmost app instead of mutating the user's real clipboard
    /// or depending on the live workspace. `onPasteboardWrite` reports the changeCount our
    /// own write produced so the poller can skip re-capturing it (default no-op for tests).
    public init(
        pasteboard: NSPasteboard = .general,
        frontmost: @escaping () -> NSRunningApplication? = { NSWorkspace.shared.frontmostApplication },
        onPasteboardWrite: @escaping (Int) async -> Void = { _ in }
    ) {
        self.pasteboard = pasteboard
        self.frontmost = frontmost
        self.onPasteboardWrite = onPasteboardWrite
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
        let writtenChangeCount = writeToPasteboard(request, mode: mode)
        // Tell the poller to skip this changeCount BEFORE the keystroke so our own re-place
        // isn't re-captured as a new top row (it would otherwise dedupe only against the most
        // recent item, so a pasted OLDER clip reappears as a duplicate).
        await onPasteboardWrite(writtenChangeCount)
        guard autoPasteEnabled else { return .disabled }
        await restoreActiveApp()
        try? await Task.sleep(nanoseconds: 60_000_000) // 60 ms: let focus settle (§4.5).
        return AutoPaster.sendCommandV()
    }

    /// Copy-without-pasting (ui-07): place the request on the pasteboard with the same
    /// markers as a paste (ConcealedType for secrets, org.nspasteboard.source) and the
    /// same poller skip, but with NO app re-activation and NO synthesized ⌘V. The
    /// structural difference from paste(...) IS the feature; keep this method free of
    /// AutoPaster forever.
    public func copyToClipboard(_ request: PasteRequest) async {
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
