// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import AppKit
import CopyNestCore

/// The compact "quick strip": a wide-short horizontal bar of up to `cellCount` cells
/// over the SAME `HistoryPanelViewModel` the full list uses. Open, glance, click (or
/// ⌘1-9 / bare 1-9); ⌥⌘V again expands to the full panel. A second LAYOUT over the
/// existing data path, not a second data path: same `rows`, same masked `preview`
/// (via the shared `maskedDisplay`), same secure `pasteRow(at:)`.
public struct QuickStripView: View {
    @ObservedObject var viewModel: HistoryPanelViewModel

    /// The strip shows the first ≤ 9 rows, one per 1-9 quick-number key, so every
    /// visible cell has a working number key and the keyboard can reach all of them.
    public static let cellCount = 9
    /// Today's full panel, unchanged.
    public static let fullSize = CGSize(width: 520, height: 560)
    /// Wide + short: wide enough to render all nine cells side by side, and tall enough
    /// for the header line + a full `StripCell` (≈134pt of content) so the bottom of the
    /// cards isn't clipped. The SwiftUI frame and the AppKit window size read this one
    /// value so they can't drift.
    public static let stripSize = CGSize(width: 1040, height: 140)
    /// The ui-05 preview pane's detail column width. Read by both the SwiftUI `.frame`
    /// and the AppKit window size so the hosted content and the window can't drift.
    public static let paneWidth: CGFloat = 200
    /// The full panel WITH the preview pane: the list + a 1pt divider + the pane, derived
    /// from the same constants the layout uses so the three can't drift apart.
    public static let fullWithPaneSize = CGSize(width: fullSize.width + 1 + paneWidth, height: fullSize.height)

    public init(viewModel: HistoryPanelViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            header
            cells
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(width: QuickStripView.stripSize.width, height: QuickStripView.stripSize.height)
        .background(.regularMaterial)
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("Recent clips")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(.secondary)
            Text("⌥⌘V again for the full list")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
            Spacer()
        }
    }

    private var cells: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(Array(viewModel.stripRows.enumerated()), id: \.element.id) { index, row in
                    StripCell(
                        row: row,
                        quickNumber: index + 1,
                        isSelected: viewModel.selectedID == row.id,
                        isMasked: viewModel.isMaskedForRecording,
                        fragments: viewModel.rowMaskFragments(row),
                        typeIndicator: viewModel.settings.typeIndicator,
                        thumbnailProvider: { await viewModel.thumbnail(for: $0) }
                    )
                    .onTapGesture {
                        viewModel.pasteRow(at: index, asPlainText: false)
                    }
                }
            }
        }
    }
}

/// One strip card: type chip + quick-number badge on top, a 2-line masked-or-preview
/// text, then `source · time`. Kept its own small view so `QuickStripView.body` stays
/// inside the type-checker budget, mirroring how `HistoryRowView` is the list's row.
/// The cell renders text through the shared `maskedDisplay` gate (never its own `if`),
/// uses the icon-chip form (or no icon when the type indicator is `.none`; a full-height
/// bar has no meaning in a card), and acts only on the row index for paste, never on
/// `row.preview`. Image cells show the same gated thumbnail the list row does.
private struct StripCell: View {
    let row: HistoryRow
    let quickNumber: Int
    let isSelected: Bool
    let isMasked: Bool
    var fragments: MaskFragments? = nil
    var typeIndicator: TypeIndicator = .chip
    var thumbnailProvider: ((HistoryRow) async -> NSImage?)? = nil
    /// fix-11 D6: accepted residue, same as `HistoryRowView`'s -- survives a plain hide (the
    /// retained window never fires `onDisappear`); lock destroys the cell's identity instead.
    @State private var thumbnail: NSImage?

    private static let width: CGFloat = 104

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            topRow
            previewText
            Spacer(minLength: 0)
            meta
        }
        .padding(9)
        .frame(width: StripCell.width, height: 98, alignment: .topLeading)
        .background(background)
        .overlay(border)
        .contentShape(RoundedRectangle(cornerRadius: 8))
    }

    private var topRow: some View {
        HStack(spacing: 4) {
            if typeIndicator != .none {
                Image(systemName: row.primaryType.iconName)
                    .font(.system(size: 12))
                    .foregroundStyle(row.primaryType.indicatorColor)
                    .frame(width: 22, height: 22)
                    .background(row.primaryType.indicatorColor.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            }
            Spacer(minLength: 0)
            QuickNumberBadge(number: quickNumber)
        }
    }

    @ViewBuilder private var previewText: some View {
        // feature-17 revision (2026-07-05): the strip now renders fragments too, same as every
        // other surface (fragments are row metadata, not a decrypt) -- one rule, no carve-out.
        switch maskedDisplay(for: row, isMasked: isMasked, fragments: fragments) {
        case .masked(let spec):
            MaskedBlocks(count: spec.bulletCount, head: spec.head, tail: spec.tail, fontSize: 11.5, lineLimit: 2)
        case .text(let preview):
            Text(preview)
                .font(.system(size: 11.5))
                .lineLimit(2)
                .truncationMode(.tail)
        case .image:
            imageThumbnail
        case .unreadable:
            Text("Can't read this item")
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    /// The cell's image preview: the same gated, cached thumbnail the list row uses, loaded
    /// lazily. Falls back to a labeled name (with extension) while loading or if decode fails.
    @ViewBuilder private var imageThumbnail: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: 34, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Label(imageDisplayName(for: row), systemImage: "photo")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        }
        .task(id: row.id) {
            guard thumbnail == nil, let thumbnailProvider else { return }
            thumbnail = await thumbnailProvider(row)
        }
    }

    private var meta: some View {
        HStack(spacing: 4) {
            if let name = row.sourceAppName {
                Text(name)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(.tertiary)
            }
            RelativeAgeText(capturedAt: row.lastSeenAt ?? row.capturedAt)
                .lineLimit(1)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
    }

    private var background: some View {
        RoundedRectangle(cornerRadius: 8)
            .fill(isSelected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.06))
    }

    private var border: some View {
        RoundedRectangle(cornerRadius: 8)
            .stroke(isSelected ? Color.accentColor.opacity(0.5) : Color.clear, lineWidth: 1)
    }
}
#endif
