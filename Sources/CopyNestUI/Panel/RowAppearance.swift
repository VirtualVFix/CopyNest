// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// Per-density layout numbers, pulled out of the SwiftUI body so they are unit-testable.
/// `comfortable` is the shipped look and must not change.
struct RowDensityMetrics: Equatable {
    let verticalPadding: CGFloat
    let previewFontSize: CGFloat
    let previewLineLimit: Int
    let typeSlotSize: CGFloat   // square side of the leading type icon / bar height anchor
    let isSingleLine: Bool      // compact collapses to one line (metadata trails the preview)

    static func forDensity(_ density: RowDensity) -> RowDensityMetrics {
        switch density {
        case .compact:
            return RowDensityMetrics(
                verticalPadding: 5, previewFontSize: 12, previewLineLimit: 1,
                typeSlotSize: 16, isSingleLine: true
            )
        case .comfortable:
            return RowDensityMetrics(
                verticalPadding: 10, previewFontSize: 13, previewLineLimit: 2,
                typeSlotSize: 18, isSingleLine: false
            )
        case .rich:
            return RowDensityMetrics(
                verticalPadding: 16, previewFontSize: 15, previewLineLimit: 3,
                typeSlotSize: 24, isSingleLine: false
            )
        }
    }
}

/// The 1-9 quick-number badge (ui-02). Shared by the list row and the strip cell so the
/// two can't drift in look. 15×15 to match the row's reserved slot; callers handle the
/// empty/reserve case (the list row keeps a clear slot for rows past nine).
struct QuickNumberBadge: View {
    let number: Int
    var body: some View {
        Text("\(number)")
            .font(.system(size: 10, weight: .semibold, design: .monospaced))
            .foregroundStyle(.secondary)
            .frame(width: 15, height: 15)
            .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 3))
    }
}

/// The masked-preview rendering, a row of native secure-field bullets, optionally framed by
/// plaintext head/tail fragments (feature-17 partial-identification styles). Shared by every
/// surface that shows a masked clip (the list row, the strip cell, the detail body, the
/// popover's last clip), so none can diverge onto a different glyph. The count and any
/// fragments always come from `maskedDisplay`/`detailDisplay`'s `MaskSpec`; this view only
/// renders head + bullets + tail as one monospaced run.
struct MaskedBlocks: View {
    /// fix-09: a bullet, not the old heavy `▓` block, matching macOS's native secure-field
    /// look. A named constant so the render is unit-testable without a view inspector.
    static let glyph: Character = "•"
    let count: Int
    /// nil for hide-all or a failed short-secret guard: no fragment is shown either side.
    var head: String? = nil
    var tail: String? = nil
    var fontSize: CGFloat = 13
    var lineLimit: Int? = nil
    var body: some View {
        Text((head ?? "") + String(repeating: String(Self.glyph), count: count) + (tail ?? ""))
            .font(.system(size: fontSize, design: .monospaced))
            .foregroundStyle(.secondary)
            .lineLimit(lineLimit)
            .truncationMode(.tail)
    }
}

extension PrimaryType {
    /// The one per-type color. The icon chip and the color bar BOTH read this, so the
    /// bar can never drift from the chip (ui-04 done-criterion).
    var indicatorColor: Color {
        switch self {
        case .credential: return .red
        case .link: return .blue
        case .code: return .purple
        case .image: return .pink
        case .color: return .indigo
        case .personalInfo: return .teal
        default: return .secondary
        }
    }

    var iconName: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        case .color: return "paintpalette"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .credential: return "lock.fill"
        case .personalInfo: return "person.text.rectangle"
        case .other: return "doc.text"
        }
    }
}
#endif
