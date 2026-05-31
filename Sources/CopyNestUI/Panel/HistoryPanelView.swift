// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

public struct HistoryPanelView: View {
    @ObservedObject var viewModel: HistoryPanelViewModel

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
        .onAppear { viewModel.onAppear() }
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
            Button {
                viewModel.close()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.borderless)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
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
                        isMasked: viewModel.isMaskedForRecording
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
