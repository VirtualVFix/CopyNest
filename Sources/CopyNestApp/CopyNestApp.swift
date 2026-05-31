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

    var body: some View {
        SettingsView(settings: Binding(
            get: { delegate.settings },
            set: { delegate.update(settings: $0) }
        ))
    }
}
#endif
