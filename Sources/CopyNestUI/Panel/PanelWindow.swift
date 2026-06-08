// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import SwiftUI
import CopyNestCore

/// Borderless floating NSPanel that hosts the ⌥⌘V history view.
/// `sharingType = .none` excludes it from screen recordings (§6.5). In debug
/// builds only, `ScreenCapturePolicy` can opt into `.readOnly` so UI automation
/// can screenshot the panel; release builds are always `.none`.
@MainActor
public final class PanelWindow: NSPanel {
    public init<Content: View>(rootView: Content) {
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 520, height: 560),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        self.isFloatingPanel = true
        self.level = .floating
        self.hidesOnDeactivate = true
        self.titleVisibility = .hidden
        self.titlebarAppearsTransparent = true
        self.isMovableByWindowBackground = true
        self.standardWindowButton(.closeButton)?.isHidden = true
        self.standardWindowButton(.miniaturizeButton)?.isHidden = true
        self.standardWindowButton(.zoomButton)?.isHidden = true
        // .canJoinAllSpaces and .moveToActiveSpace are mutually exclusive; AppKit
        // throws NSInternalInconsistencyException if both are set. We want the
        // panel on every Space (Spotlight-style utility window), so keep only
        // .canJoinAllSpaces.
        self.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        // §6.5: excluded from screen capture; the debug-only opt-in flips to .readOnly.
        self.sharingType = ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none

        let hosting = NSHostingView(rootView: rootView)
        hosting.translatesAutoresizingMaskIntoConstraints = false
        let container = NSView()
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        self.contentView = container
    }

    public func show(near point: NSPoint? = nil) {
        if let point {
            setFrameTopLeftPoint(point)
        } else {
            center()
        }
        makeKeyAndOrderFront(nil)
    }

    public func hide() {
        orderOut(nil)
    }
}
#endif
