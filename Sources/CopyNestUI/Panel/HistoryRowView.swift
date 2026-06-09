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
    /// 1-9 for the first nine rows (ui-02 quick numbers); nil otherwise. Reserves its
    /// slot even when nil so the type icons stay aligned down the list.
    var quickNumber: Int? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            selectionIndicator
            quickNumberBadge
            typeIcon
            VStack(alignment: .leading, spacing: 4) {
                content
                metadata
            }
            Spacer(minLength: 0)
            trailingMeta
        }
        .padding(.horizontal, 12)
        .padding(.vertical, density.verticalPadding)
        .contentShape(Rectangle())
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

    private var typeIcon: some View {
        Group {
            if row.pinned {
                Image(systemName: "pin.fill")
                    .foregroundStyle(.orange)
            }
            Image(systemName: row.primaryType.iconName)
                .foregroundStyle(row.primaryType.iconColor)
        }
        .font(.system(size: 14))
        .frame(width: row.pinned ? 36 : 18, alignment: .leading)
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
                .font(.system(size: 13))
                .lineLimit(2)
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

private extension RowDensity {
    /// ui-01 wires density to row spacing only; ui-04 extends it to full layouts
    /// (font sizes, line limits, the rich multi-line row). `comfortable` keeps the
    /// pre-ui-01 padding so the default look is unchanged.
    var verticalPadding: CGFloat {
        switch self {
        case .compact: return 5
        case .comfortable: return 10
        case .rich: return 16
        }
    }
}

private extension PrimaryType {
    var iconName: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        case .color: return "paintpalette"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .credential: return "lock.fill"
        case .other: return "doc.text"
        }
    }
    var iconColor: Color {
        switch self {
        case .credential: return .red
        case .link: return .blue
        case .code: return .purple
        case .image: return .pink
        case .color: return .indigo
        default: return .secondary
        }
    }
}
#endif
