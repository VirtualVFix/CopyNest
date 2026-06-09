// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

struct HistoryRowView: View {
    let row: HistoryRow
    let isSelected: Bool
    let isMasked: Bool
    var density: RowDensity = .comfortable
    var typeIndicator: TypeIndicator = .chip
    /// 1-9 for the first nine rows (ui-02 quick numbers); nil otherwise. Reserves its
    /// slot even when nil so the type icons stay aligned down the list.
    var quickNumber: Int? = nil
    /// ui-03: when on, the selected/hovered row grows a Paste·Pin·Delete cluster.
    var inlineActions: Bool = false
    /// Inline-cluster callbacks. The row passes only its `id` semantics up; it never
    /// reads `row.preview` to act, so a masked credential row stays masked.
    var onPasteRow: () -> Void = {}
    var onPinRow: () -> Void = {}
    var onDeleteRow: () -> Void = {}

    @State private var isHovered = false

    private var metrics: RowDensityMetrics { RowDensityMetrics.forDensity(density) }

    /// Reveal the inline cluster on the active row only: selected covers the keyboard
    /// path, hovered covers a mouse user gliding the list without clicking.
    private var showsInlineActions: Bool {
        inlineActions && (isSelected || isHovered)
    }

    /// The leading type column reserves double width when pinned so the pin marker and
    /// the glyph/bar sit side by side without shoving the preview text. Shared by the
    /// chip and bar so the two stay column-aligned.
    private var typeSlotWidth: CGFloat {
        row.pinned ? metrics.typeSlotSize * 2 : metrics.typeSlotSize
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            selectionIndicator
            quickNumberBadge
            typeIndicatorView
            primaryColumn
            Spacer(minLength: 0)
            if showsInlineActions {
                inlineActionCluster
            }
            trailingMeta
        }
        .padding(.horizontal, 12)
        .padding(.vertical, metrics.verticalPadding)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    /// Paste · Pin · Delete on the active row. Each control is a concrete `.plain`
    /// Button with `.contentShape` on its label, so it consumes its own hit and never
    /// falls through to the list's row-body `.onTapGesture`. The cluster reads no
    /// content: it renders fixed symbols and acts on the row id via the closures.
    /// Kept as a separate `@ViewBuilder` so `body` stays inside the type-checker budget.
    @ViewBuilder private var inlineActionCluster: some View {
        HStack(spacing: 8) {
            inlineActionButton(
                systemName: "arrow.right.doc.on.clipboard",
                help: "Paste",
                action: onPasteRow
            )
            inlineActionButton(
                systemName: row.pinned ? "pin.slash" : "pin",
                help: row.pinned ? "Unpin" : "Pin",
                action: onPinRow
            )
            inlineActionButton(
                systemName: "trash",
                help: "Delete",
                action: onDeleteRow
            )
        }
    }

    private func inlineActionButton(
        systemName: String,
        help: String,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: 12))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(help)
    }

    /// `compact` reads as one visual line: the preview keeps layout priority and
    /// truncates before the trailing metadata is squeezed out. `comfortable`/`rich`
    /// keep the two-line stacked layout (preview over metadata).
    @ViewBuilder private var primaryColumn: some View {
        if metrics.isSingleLine {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                content
                    .layoutPriority(1)
                compactMetadata
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                content
                metadata
            }
        }
    }

    @ViewBuilder private var selectionIndicator: some View {
        Rectangle()
            .fill(isSelected ? Color.accentColor : .clear)
            .frame(width: 3)
    }

    private var quickNumberBadge: some View {
        Group {
            if let quickNumber {
                Text("\(quickNumber)")
                    .font(.system(size: 10, weight: .semibold, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 15, height: 15)
                    .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
            } else {
                Color.clear.frame(width: 15, height: 15)
            }
        }
    }

    /// Leading type element. `chip` is the colored SF Symbol; `bar` is a color-only
    /// vertical bar (the color carries the type signal, so the symbol is dropped).
    /// Both branches read `row.primaryType.indicatorColor` so chip and bar can't drift.
    @ViewBuilder private var typeIndicatorView: some View {
        switch typeIndicator {
        case .chip:
            typeIconChip
        case .bar:
            HStack(spacing: 4) {
                if row.pinned {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: metrics.typeSlotSize * 0.7))
                }
                Capsule()
                    .fill(row.primaryType.indicatorColor)
                    .frame(width: 3)
                    .frame(maxHeight: .infinity)
            }
            .frame(width: typeSlotWidth, alignment: .leading)
        }
    }

    private var typeIconChip: some View {
        Group {
            if row.pinned {
                Image(systemName: "pin.fill")
                    .foregroundStyle(.orange)
            }
            Image(systemName: row.primaryType.iconName)
                .foregroundStyle(row.primaryType.indicatorColor)
        }
        .font(.system(size: metrics.typeSlotSize * 0.78))
        .frame(width: typeSlotWidth, alignment: .leading)
    }

    @ViewBuilder private var content: some View {
        // A credential carries an empty preview (feature-01 never decrypts it), so mask
        // it like a redacted row instead of letting it render as "(empty)".
        if isMasked || row.redacted || row.primaryType == .credential {
            Text(String(repeating: "▓", count: min(28, max(8, row.preview.count))))
                .font(.system(size: 13, design: .monospaced))
                .foregroundStyle(.secondary)
        } else {
            Text(row.preview.isEmpty ? "(empty)" : row.preview)
                .font(.system(size: metrics.previewFontSize))
                .lineLimit(metrics.previewLineLimit)
                .truncationMode(.tail)
        }
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            if let name = row.sourceAppName {
                Text(name)
                    .foregroundStyle(.secondary)
            }
            Text("·")
                .foregroundStyle(.tertiary)
            Text(row.capturedAt, style: .relative)
                .foregroundStyle(.secondary)
            if let expiresAt = row.expiresAt {
                Text("·")
                    .foregroundStyle(.tertiary)
                Label {
                    Text(expiresAt, style: .relative)
                } icon: {
                    Image(systemName: "timer")
                }
                .foregroundStyle(.orange)
            }
        }
        .font(.system(size: 11))
    }

    /// Condensed metadata for the compact single-line row: source app (if it fits)
    /// and the relative capture time, kept on the preview's line. It yields to the
    /// preview (lower layout priority) so the preview truncates first.
    private var compactMetadata: some View {
        HStack(spacing: 4) {
            if let name = row.sourceAppName {
                Text(name)
                    .lineLimit(1)
                    .layoutPriority(-1)
                Text("·")
                    .foregroundStyle(.tertiary)
            }
            Text(row.capturedAt, style: .relative)
                .lineLimit(1)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
    }

    private var trailingMeta: some View {
        Text(byteSizePretty)
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(.tertiary)
    }

    private var byteSizePretty: String {
        ByteSizeFormat.row.string(fromByteCount: Int64(row.byteSize))
    }
}

/// Shared formatters. `ByteCountFormatter` is expensive to allocate and rows
/// render frequently in the panel's scrolling list. MainActor-isolated because
/// `ByteCountFormatter` is not `Sendable` and all callers run on the main actor.
@MainActor
enum ByteSizeFormat {
    static let row: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useBytes, .useKB, .useMB]
        f.countStyle = .file
        return f
    }()

    static let total: ByteCountFormatter = {
        let f = ByteCountFormatter()
        f.allowedUnits = [.useKB, .useMB]
        f.countStyle = .file
        return f
    }()
}
#endif
