// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import CoreGraphics
import Foundation

@MainActor
public final class ScreenRecordingDetector: ObservableObject {
    @Published public private(set) var isRecording: Bool = false
    private var timer: Timer?
    private let preflight: () -> Bool
    private let request: () -> Bool
    private let windowListProvider: () -> [[String: Any]]

    public init(
        preflight: @escaping () -> Bool = { CGPreflightScreenCaptureAccess() },
        request: @escaping () -> Bool = { CGRequestScreenCaptureAccess() },
        windowListProvider: @escaping () -> [[String: Any]] = { ScreenRecordingDetector.fetchWindowList() }
    ) {
        self.preflight = preflight
        self.request = request
        self.windowListProvider = windowListProvider
    }

    /// Whether Screen Recording is granted, read with NO prompt (CGPreflight never prompts).
    public func isScreenRecordingGranted() -> Bool { preflight() }

    /// Trigger the in-process Screen Recording grant and report whether it's now granted. Unlike the
    /// preflight, `CGRequestScreenCaptureAccess()` SHOWS the system prompt the first time and
    /// registers the app in the Screen Recording TCC list, so a "Grant access" click does something
    /// real (and, after this, the System Settings deep-link actually lists the app). It only prompts
    /// once per app; later calls just return the current grant. Called in response to a user click.
    @discardableResult
    public func requestAccess() -> Bool { request() }

    /// Returns whether the detector is now running. Idempotent: a no-op `true` if already running.
    /// When the preflight is DENIED it returns `false` WITHOUT touching the window list (no probe, no
    /// prompt) so the caller can post `screenRecordingNeeded` instead. This is the ui-15 launch-probe
    /// removal: nothing reads CGWindowList until Screen Recording is granted.
    @discardableResult
    public func start(interval: TimeInterval = 2.0) -> Bool {
        if timer != nil { return true }
        guard preflight() else { return false }
        update()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
        return true
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func update() {
        let recording = Self.detect(windows: windowListProvider())
        if recording != isRecording {
            isRecording = recording
        }
    }

    /// The single live OS-touching edge (mirrors SystemPasteboardSnapshot.pasteboardAccess).
    public static func fetchWindowList() -> [[String: Any]] {
        (CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]]) ?? []
    }

    /// Pure decision over an already-fetched window list, split out so the
    /// heuristic is unit-testable without the live CGWindowList call.
    static func detect(windows: [[String: Any]]) -> Bool {
        for window in windows {
            if let sharingState = window[kCGWindowSharingState as String] as? Int,
               sharingState != Int(CGWindowSharingType.none.rawValue) {
                if let ownerName = window[kCGWindowOwnerName as String] as? String,
                   recordingOwnerHints.contains(where: { ownerName.localizedCaseInsensitiveContains($0) }) {
                    return true
                }
            }
        }
        return false
    }

    private static let recordingOwnerHints = [
        "screencapture", "QuickTime", "Loom", "OBS", "ScreenCaptureKit",
        "ScreenFlow", "Camtasia", "ZoomShare", "Webex Screen"
    ]
}
#endif
