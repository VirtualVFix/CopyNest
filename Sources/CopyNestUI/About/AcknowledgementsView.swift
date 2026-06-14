// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// The Acknowledgements window (ux #14 sheet): the app's GPL + the bundled dependency licenses.
/// Listing each dependency and showing its full bundled text is the GPL-compliance surface.
/// Static metadata from Acknowledgement.all; full texts via the injectable LicenseTextLoader.
public struct AcknowledgementsView: View {
    private let loader: LicenseTextLoader
    @State private var selected: Acknowledgement

    /// `focus` pre-selects an entry (the About "License" button passes .copyNestGPL); nil starts
    /// on the first entry. `loader` defaults to the real bundle; tests inject one.
    public init(focus: Acknowledgement? = nil, loader: LicenseTextLoader = LicenseTextLoader()) {
        self.loader = loader
        _selected = State(initialValue: focus ?? .copyNestGPL)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Open-source components").font(.headline)
            Text("CopyNest is GPL v3. These libraries ship inside it.")
                .font(.callout).foregroundStyle(.secondary)
            ForEach(Acknowledgement.all, id: \.name) { ack in
                Button { selected = ack } label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(ack.name).font(.callout).bold()
                            Text(ack.blurb).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(ack.licenseName).font(.caption).foregroundStyle(.secondary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(ack == selected ? Color.secondary.opacity(0.12) : .clear)
            }
            Divider()
            ScrollView {
                Text(loader.text(for: selected))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("Full license texts are bundled in the app and linked from the source repository.")
                .font(.caption2).foregroundStyle(.tertiary)
        }
        .padding(20)
        .frame(width: 460, height: 520)
    }
}
#endif
