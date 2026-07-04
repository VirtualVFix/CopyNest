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
        // NOT hidesOnDeactivate: this is an accessory app showing a non-activating panel,
        // so the app is almost always "inactive". hidesOnDeactivate would drop the panel
        // into AppKit's hidden-by-deactivate set once anything (Settings/About) activates
        // the app and it deactivates again; the panel then refuses to surface on
        // makeKeyAndOrderFront while inactive and re-appears on the next activation (i.e.
        // ghosting in alongside the Settings window). Click-away close is done explicitly
        // in resignKey() instead.
        self.hidesOnDeactivate = false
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

    /// Fired after the panel orders out, whatever initiated the hide: the X/⎋ close
    /// (onClose), a successful paste, lockNow, or the resignKey click-away that never
    /// reaches the app delegate. The app wires this to the VM's panelDidHide() so the
    /// pending expiry reload dies with the panel's visibility.
    public var onHide: (() -> Void)?

    /// fix-09 #3: veto the click-away auto-hide while true. The system auth sheet (Touch ID /
    /// password) takes `NSApp.keyWindow` away from the panel, which `resignKey()` cannot tell
    /// apart from a real click-away; without this the panel closes mid-auth and the reveal is
    /// cancelled before the secret ever shows. The app wires this to the VM's
    /// `isAuthenticating`. Defaults to a constant `false` so a panel built without wiring
    /// (every test, and any caller that doesn't need it) behaves exactly as before.
    public var suppressAutoHide: @MainActor () -> Bool = { false }

    public func hide() {
        orderOut(nil)
        onHide?()
    }

    /// Click-away / focus-loss close. We replace the dropped `hidesOnDeactivate` with an
    /// explicit dismiss: when the panel loses key status and key did NOT move to one of the
    /// panel's own child windows, close it. The check is deferred a turn because the
    /// key-window handoff isn't settled while `resignKey()` runs (NSApp.keyWindow can still
    /// read the old value or nil), which would misfire.
    public override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isVisible else { return }
            let belongsToPanel = Self.keyWindowBelongsToPanel(NSApp.keyWindow, panel: self)
            if Self.shouldAutoHide(keyBelongsToPanel: belongsToPanel, suppressed: self.suppressAutoHide()) {
                self.hide()
            }
        }
    }

    /// The resignKey close decision, pure so it unit-tests without a real key-window handoff
    /// (unstable under `swift test`, per `keyWindowBelongsToPanel`'s note). Never hide when key
    /// stayed within the panel's own hierarchy, or while the caller has suppressed auto-hide
    /// (the auth sheet is up).
    static func shouldAutoHide(keyBelongsToPanel: Bool, suppressed: Bool) -> Bool {
        !keyBelongsToPanel && !suppressed
    }

    /// True when `keyWindow` is the panel itself or one of its descendant child windows.
    /// The view-options popover (HistoryPanelView) opens as a child window of the panel and
    /// takes key, which would otherwise read as a click-away and dismiss the panel; walking
    /// the `parent` chain back to the panel keeps it open while the popover is up.
    static func keyWindowBelongsToPanel(_ keyWindow: NSWindow?, panel: NSWindow) -> Bool {
        ancestryContains(panel, from: keyWindow) { $0.parent }
    }

    /// Generic upward walk: does following `parent` from `start` reach `target`? Pulled out
    /// of the NSWindow specifics so the popover-stays-open logic unit-tests without building
    /// a real window hierarchy (`addChildWindow` is unstable under `swift test`).
    static func ancestryContains<Node: AnyObject>(
        _ target: Node, from start: Node?, parent: (Node) -> Node?
    ) -> Bool {
        var node = start
        while let current = node {
            if current === target { return true }
            node = parent(current)
        }
        return false
    }

    /// Resize the panel in place to `size`, keeping the TOP-LEFT corner fixed so the
    /// panel grows/shrinks downward (the strip and the full panel share a top edge, so
    /// the rows the user is already looking at don't jump), then clamp onto the active
    /// screen's `visibleFrame` so a grown panel never spills off-screen. Multi-monitor
    /// safe: clamps against the screen the panel is currently on, the same active-screen
    /// discipline `center()` / `show(near:)` already follow.
    public func setContentSize(_ size: NSSize, anchoredTopLeft: Bool) {
        let topLeft = NSPoint(x: frame.minX, y: frame.maxY)
        super.setContentSize(size)
        if anchoredTopLeft {
            setFrameTopLeftPoint(topLeft)
        }
        clampOntoActiveScreen()
    }

    private func clampOntoActiveScreen() {
        guard let visible = (screen ?? NSScreen.main)?.visibleFrame else { return }
        var f = frame
        f.origin.x = min(max(f.minX, visible.minX), visible.maxX - f.width)
        f.origin.y = min(max(f.minY, visible.minY), visible.maxY - f.height)
        setFrame(f, display: true)
    }
}
#endif
