// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import AppKit
import CopyNestCore

public struct HistoryPanelView: View {
    @ObservedObject var viewModel: HistoryPanelViewModel
    @State private var showViewOptions = false
    @State private var keyMonitor: Any?

    public init(viewModel: HistoryPanelViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider()
            categoryPills
            Divider()
            if viewModel.isMaskedForRecording {
                MaskedRecordingBanner()
            }
            rowList
            Divider()
            footer
        }
        .frame(width: 520, height: 560)
        .background(.regularMaterial)
        .onAppear { viewModel.onAppear(); installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
    }

    /// Local key monitor for the panel's own key events. ↩ pastes the selected row,
    /// ⌥↩ pastes it as plain text. Scoped to `PanelWindow` so it never fires for the
    /// Settings window, and installed once (guarded) for the panel's lifetime.
    /// ui-02 extends this with the ⌘1-9 / bare-1-9 quick-number keys.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            // Read the Sendable primitives off the event before hopping isolation; the
            // non-Sendable NSEvent itself never crosses the MainActor boundary.
            guard event.window is PanelWindow, event.keyCode == 36 else { return event } // 36 = Return
            let asPlainText = event.modifierFlags.contains(.option)
            MainActor.assumeIsolated { viewModel.pasteSelected(asPlainText: asPlainText) }
            return nil // consume so the keystroke doesn't reach the search field
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    private var searchHeader: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            TextField("Search history…", text: $viewModel.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 14))
            Text("⌥⌘V")
                .font(.system(size: 11, weight: .medium, design: .monospaced))
                .foregroundStyle(.tertiary)
            viewOptionsButton
            closeButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var viewOptionsButton: some View {
        Button { showViewOptions.toggle() } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .buttonStyle(.borderless)
        .help("View options")
        .popover(isPresented: $showViewOptions, arrowEdge: .top) {
            viewOptionsPopover
        }
    }

    private var closeButton: some View {
        Button { viewModel.close() } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
    }

    /// Same controls as the Settings View tab, writing through the view model so a
    /// change here re-renders the panel immediately and propagates to the app.
    private var viewOptionsPopover: some View {
        Form {
            ViewSettingsControls(settings: Binding(
                get: { viewModel.settings },
                set: { viewModel.setSettings($0) }
            ))
        }
        .padding(12)
        .frame(width: 280)
    }

    private var categoryPills: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 6) {
                ForEach(CategoryFilter.allCases) { filter in
                    CategoryPill(
                        filter: filter,
                        isSelected: viewModel.activeFilter == filter,
                        count: viewModel.count(for: filter)
                    ) {
                        viewModel.activeFilter = filter
                    }
                }
            }
            .padding(.horizontal, 14)
        }
        .padding(.vertical, 8)
    }

    private var rowList: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(viewModel.rows) { row in
                    HistoryRowView(
                        row: row,
                        isSelected: viewModel.selectedID == row.id,
                        isMasked: viewModel.isMaskedForRecording,
                        density: viewModel.settings.rowDensity
                    )
                    .onTapGesture { viewModel.select(row.id) }
                    .background(viewModel.selectedID == row.id ? Color.accentColor.opacity(0.12) : Color.clear)
                    Divider()
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 4) {
            HStack(spacing: 16) {
                FooterHint(key: "↩", label: "paste")
                FooterHint(key: "⌥↩", label: "paste as text")
                FooterHint(key: "⌘P", label: "pin")
                FooterHint(key: "⌫", label: "delete")
            }
            .font(.system(size: 11))
            .foregroundStyle(.secondary)

            HStack {
                Text("\(viewModel.rows.count) items · \(viewModel.totalBytesPretty)")
                Spacer()
                if viewModel.showsAccessibilityHint {
                    Text("Enable one-key paste in Settings")
                        .foregroundStyle(.orange)
                }
                Text(viewModel.cloudStatusText)
            }
            .font(.system(size: 11))
            .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
    }
}

private struct FooterHint: View {
    let key: String
    let label: String
    var body: some View {
        HStack(spacing: 4) {
            Text(key)
                .font(.system(size: 11, design: .monospaced))
                .padding(.horizontal, 4)
                .padding(.vertical, 1)
                .background(Color.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
            Text(label)
        }
    }
}

private struct MaskedRecordingBanner: View {
    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
            Text("Recording detected. Contents hidden.")
                .font(.system(size: 12, weight: .medium))
            Spacer()
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(Color.orange.opacity(0.08))
    }
}
#endif
