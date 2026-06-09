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
    private var capturedActiveApp: NSRunningApplication?

    /// `pasteboard` is injectable so tests can assert against a private pasteboard
    /// instead of mutating the user's real clipboard.
    public init(pasteboard: NSPasteboard = .general) {
        self.pasteboard = pasteboard
    }

    public func rememberActiveApp() {
        capturedActiveApp = NSWorkspace.shared.frontmostApplication
    }

    public func paste(_ request: PasteRequest, mode: Mode, autoPasteEnabled: Bool) async -> AutoPasteResult {
        writeToPasteboard(request, mode: mode)
        guard autoPasteEnabled else { return .disabled }
        await restoreActiveApp()
        try? await Task.sleep(nanoseconds: 60_000_000) // 60 ms: let focus settle (§4.5).
        return AutoPaster.sendCommandV()
    }

    func writeToPasteboard(_ request: PasteRequest, mode: Mode) {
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
    }

    private func restoreActiveApp() async {
        guard let app = capturedActiveApp, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        app.activate(options: [])
    }
}
#endif
