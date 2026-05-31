// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import Foundation

@MainActor
public final class PasteCoordinator {
    public enum Mode: Sendable {
        case fullFormats
        case plainTextOnly
    }

    private var capturedActiveApp: NSRunningApplication?

    public init() {}

    public func rememberActiveApp() {
        capturedActiveApp = NSWorkspace.shared.frontmostApplication
    }

    public func paste(item: ClipItem, payloads: [ContentRef: Data], plainText: String?, mode: Mode, autoPasteEnabled: Bool) async -> AutoPasteResult {
        writeToPasteboard(item: item, payloads: payloads, plainText: plainText, mode: mode)
        guard autoPasteEnabled else { return .disabled }
        await restoreActiveApp()
        try? await Task.sleep(nanoseconds: 60_000_000) // 60 ms: let focus settle (§4.5).
        return AutoPaster.sendCommandV()
    }

    private func writeToPasteboard(item: ClipItem, payloads: [ContentRef: Data], plainText: String?, mode: Mode) {
        let pb = NSPasteboard.general
        pb.clearContents()

        switch mode {
        case .plainTextOnly:
            if let plainText {
                pb.setString(plainText, forType: .string)
            }
        case .fullFormats:
            for ref in item.contentRefs {
                guard let data = payloads[ref] else { continue }
                pb.setData(data, forType: NSPasteboard.PasteboardType(ref.uti))
            }
        }
    }

    private func restoreActiveApp() async {
        guard let app = capturedActiveApp, app.processIdentifier != ProcessInfo.processInfo.processIdentifier else { return }
        app.activate(options: [])
    }
}
#endif
