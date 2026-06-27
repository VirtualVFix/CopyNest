// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore
import CopyNestUI

@main
struct CopyNestApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate

    var body: some Scene {
        Settings {
            SettingsRoot(delegate: appDelegate)
        }
    }
}

struct SettingsRoot: View {
    @ObservedObject var delegate: AppDelegate
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        SettingsView(settings: Binding(
            get: { delegate.settings },
            set: { delegate.update(settings: $0) }
        ), makeLogsViewModel: { delegate.makeLogsViewModel() },
           makePermissionsViewModel: { delegate.makePermissionsViewModel() })
        // Capture SwiftUI's Settings-scene action so the AppKit status-bar menu can
        // reopen Settings without the private `showSettingsWindow:` selector (which
        // logs "Please use SettingsLink…" on macOS 14+). See AppDelegate.openSettings().
        .onAppear { SettingsLauncher.shared.open = { openSettings() } }
    }
}

/// Bridges SwiftUI's `openSettings` environment action to AppKit code.
/// The `NSStatusItem` menu lives in `AppDelegate` (not a SwiftUI scene), so it
/// can't call `SettingsLink`/`openSettings` directly; `SettingsRoot` stashes the
/// action here the first time the Settings window appears.
@MainActor
final class SettingsLauncher {
    static let shared = SettingsLauncher()
    var open: (() -> Void)?
    private init() {}
}
#endif
