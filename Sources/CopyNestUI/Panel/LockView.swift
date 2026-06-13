// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI

/// The locked panel body (ux #9 / ui-design.md §9): lock glyph, the product line,
/// one Unlock button that re-runs the gate. The password fallback is the SYSTEM
/// auth sheet's own field (deviceOwnerAuthentication provides it); this view never
/// collects credentials and renders no history content.
struct LockView: View {
    @ObservedObject var viewModel: HistoryPanelViewModel

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "lock.fill")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("CopyNest is locked")
                .font(.system(size: 17, weight: .semibold))
            Text("Touch ID or your password to view your history")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Button("Unlock") { viewModel.requestUnlock() }
                .keyboardShortcut(.defaultAction)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
#endif
