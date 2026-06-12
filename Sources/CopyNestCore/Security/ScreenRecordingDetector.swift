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

    public init() {}

    public func start(interval: TimeInterval = 2.0) {
        stop()
        update()
        timer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.update() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func update() {
        let recording = Self.detect()
        if recording != isRecording {
            isRecording = recording
        }
    }

    /// Heuristic detection: enumerate windows with on-screen sharing state.
    /// CGWindowListCopyWindowInfo's `kCGWindowSharingState` reveals if any window is being shared.
    public static func detect() -> Bool {
        guard let infoList = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else {
            return false
        }
        return detect(windows: infoList)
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
