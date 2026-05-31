// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(AppKit)
import AppKit
import Foundation

@MainActor
public final class WorkspaceObserver {
    public private(set) var lastActiveBundleID: String?
    public private(set) var lastActiveName: String?
    // Invariant: `observer` is mutated only through `self` on the main actor
    // (`start`/`stop`, enforced by @MainActor). ARC runs `deinit` only when no
    // other reference to `self` exists, so the `nonisolated` deinit read cannot
    // race a `start`/`stop` write — nothing is alive to issue one. The
    // `nonisolated(unsafe)` annotation suppresses the Swift 6 isolation error for
    // that deinit access; it does NOT make the field thread-safe. If a future
    // `stop()` is ever called off the main actor, this invariant breaks.
    private nonisolated(unsafe) var observer: NSObjectProtocol?
    private let onChange: @MainActor (String?, String?) -> Void

    public init(onChange: @escaping @MainActor (String?, String?) -> Void) {
        self.onChange = onChange
        self.lastActiveBundleID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        self.lastActiveName = NSWorkspace.shared.frontmostApplication?.localizedName
    }

    public func start() {
        let center = NSWorkspace.shared.notificationCenter
        observer = center.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] note in
            guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
            Task { @MainActor in
                guard let self else { return }
                self.lastActiveBundleID = app.bundleIdentifier
                self.lastActiveName = app.localizedName
                self.onChange(app.bundleIdentifier, app.localizedName)
            }
        }
    }

    public func stop() {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        observer = nil
    }

    deinit {
        if let observer {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
#endif
