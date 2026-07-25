// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import AppKit
import CopyNestCore

/// The inline-action cluster's fixed content, one entry per rendered button. `reveal` and
/// `moveToSecure` are mutually exclusive (fix-09 #2): a row emits exactly one of them, always
/// in the leading slot, so the control never jumps position as a row's secret shape changes.
enum InlineRowAction: Equatable {
    case reveal(revealed: Bool)
    case moveToSecure
    case paste
    case pin(pinned: Bool)
    case delete
}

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
    /// Post-auth revealed plaintext for this row (feature-05), or nil. Passed straight
    /// into `maskedDisplay`'s sanctioned bypass slot; nil by default keeps masking.
    var revealedText: String? = nil
    /// feature-17: any guarded head/tail fragments the VM decrypted for this row. Defaults to
    /// the conservative nil so a caller that doesn't opt in renders exactly as before.
    var fragments: MaskFragments? = nil
    /// Inline-cluster callbacks. The row passes only its `id` semantics up; it never
    /// reads `row.preview` to act, so a masked credential row stays masked.
    var onPasteRow: () -> Void = {}
    var onPinRow: () -> Void = {}
    var onMoveToSecureRow: () -> Void = {}
    var onDeleteRow: () -> Void = {}
    /// Toggle the inline reveal (the eye / ⌘R). No-op default so a non-reveal call site
    /// (the strip cell) compiles unchanged.
    var onToggleReveal: () -> Void = {}
    /// The active search needle (trimmed), highlighted inside the preview's `.text`
    /// branch only. Empty by default, so a no-search render is byte-identical.
    var searchNeedle: String = ""
    /// Loads a decoded thumbnail for an image row, gated + cached in the view model. nil for
    /// a non-image/secret row or while loading; the row falls back to the type icon. Optional
    /// so the strip cell and previews that don't need thumbnails compile unchanged.
    var thumbnailProvider: ((HistoryRow) async -> NSImage?)? = nil

    @State private var isHovered = false
    /// fix-11 D6: accepted residue. The panel window is built once and hidden via `orderOut`,
    /// so this survives a plain hide even after the VM's `imageThumbnailCache` clears (no
    /// `onDisappear` fires in a hidden retained hierarchy). Lock clears it structurally
    /// (`rows = []` destroys this row's identity); do not add a per-view wipe hook for it.
    @State private var thumbnail: NSImage?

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
            quickNumberBadge
            typeIndicatorView
            primaryColumn
            Spacer(minLength: 0)
            if showsInlineActions {
                inlineActionCluster
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, metrics.verticalPadding)
        .contentShape(Rectangle())
        .onHover { isHovered = $0 }
    }

    /// The fixed inline-action order (fix-09 #2): a mutually exclusive leading slot -- reveal
    /// on a secret-shaped row, Move-to-Secure otherwise -- then Paste, Pin, Delete. Pulled out
    /// of the view so the "same slot, no jump" contract is unit-tested without a view
    /// inspector; `inlineActionCluster` below renders straight off this list.
    static func inlineActionOrder(isSecretShaped: Bool, revealed: Bool, pinned: Bool) -> [InlineRowAction] {
        [isSecretShaped ? .reveal(revealed: revealed) : .moveToSecure, .paste, .pin(pinned: pinned), .delete]
    }

    /// The leading Reveal-or-Secure slot, then Paste · Pin · Delete, on the active row. Each
    /// control is a concrete `.plain` Button with `.contentShape` on its label, so it consumes
    /// its own hit and never falls through to the list's row-body `.onTapGesture`. The cluster
    /// reads no content: it renders fixed symbols and acts on the row id via the closures.
    /// Kept as a separate `@ViewBuilder` so `body` stays inside the type-checker budget.
    @ViewBuilder private var inlineActionCluster: some View {
        let actions = Self.inlineActionOrder(
            isSecretShaped: isSecretShaped(row), revealed: revealedText != nil, pinned: row.pinned
        )
        HStack(spacing: 8) {
            ForEach(Array(actions.enumerated()), id: \.offset) { _, action in
                inlineActionButton(for: action)
            }
        }
    }

    @ViewBuilder private func inlineActionButton(for action: InlineRowAction) -> some View {
        switch action {
        case .reveal(let revealed):
            inlineActionButton(
                systemName: revealed ? "eye.slash" : "eye",
                help: revealed ? "Hide" : "Reveal (Touch ID)",
                action: onToggleReveal
            )
        case .moveToSecure:
            // ui-17: escalate a non-secret row to the Secrets category. Reads no content: a
            // fixed symbol acting on the row id via the closure.
            inlineActionButton(systemName: "lock.shield", help: "Move to Secure", action: onMoveToSecureRow)
        case .paste:
            inlineActionButton(systemName: "arrow.right.doc.on.clipboard", help: "Paste", action: onPasteRow)
        case .pin(let pinned):
            inlineActionButton(
                systemName: pinned ? "pin.slash" : "pin",
                help: pinned ? "Unpin" : "Pin",
                action: onPinRow
            )
        case .delete:
            inlineActionButton(systemName: "trash", help: "Delete", action: onDeleteRow)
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

    private var quickNumberBadge: some View {
        Group {
            if let quickNumber {
                QuickNumberBadge(number: quickNumber)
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
        case .none:
            // Plain list: no type icon, no color bar. The pin (a user-set state, not a type
            // signal) still shows; the slot keeps its width so rows stay aligned.
            Group {
                if row.pinned {
                    Image(systemName: "pin.fill")
                        .foregroundStyle(.orange)
                        .font(.system(size: metrics.typeSlotSize * 0.78))
                }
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
        // The mask gate is the shared `maskedDisplay` helper, so the strip cell can't
        // diverge from the row. A credential carries an empty preview (feature-01 never
        // decrypts it), so it masks like a redacted row instead of rendering "(empty)".
        switch maskedDisplay(for: row, isMasked: isMasked, revealedText: revealedText,
                             fragments: fragments) {
        case .masked(let spec):
            MaskedBlocks(count: spec.bulletCount, head: spec.head, tail: spec.tail, lineLimit: metrics.previewLineLimit)
        case .text(let preview):
            Text(highlightedPreview(preview, needle: searchNeedle))
                .font(.system(size: metrics.previewFontSize))
                .lineLimit(metrics.previewLineLimit)
                .truncationMode(.tail)
        case .image:
            imageThumbnail
        case .unreadable:
            Text("Can't read this item")
                .font(.system(size: metrics.previewFontSize))
                .foregroundStyle(.secondary)
                .lineLimit(metrics.previewLineLimit)
        }
    }

    /// The row's image preview: a small decoded thumbnail, loaded lazily and cached in the
    /// VM. Falls back to a labeled icon while loading or if the decode fails, so the row is
    /// never blank. The `.task` re-runs per row id (LazyVStack reuse).
    @ViewBuilder private var imageThumbnail: some View {
        Group {
            if let thumbnail {
                Image(nsImage: thumbnail)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: 180, alignment: .leading)
                    .frame(maxHeight: metrics.isSingleLine ? 18 : 52, alignment: .leading)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Label(imageDisplayName(for: row), systemImage: "photo")
                    .font(.system(size: metrics.previewFontSize))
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

    private var separatorDot: some View {
        Text("·").foregroundStyle(.tertiary)
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            if let name = row.sourceAppName {
                Text(name)
                    .foregroundStyle(.secondary)
            }
            separatorDot
            RelativeAgeText(capturedAt: row.lastSeenAt ?? row.capturedAt)
                .foregroundStyle(.tertiary)
            separatorDot
            Text(byteSizePretty)
                .foregroundStyle(.tertiary)
            if let expiresAt = row.expiresAt {
                separatorDot
                Label {
                    Text(RelativeTimeFormat.remaining(until: expiresAt))
                } icon: {
                    Image(systemName: "timer")
                }
                // Gray, not orange: the TTL is ambient metadata, not a warning. Matches the
                // muted age/size next to it so the row's preview stays the focal point.
                .foregroundStyle(.tertiary)
            }
        }
        .font(.system(size: 11))
    }

    /// Condensed metadata for the compact single-line row: source app (if it fits),
    /// the relative capture time, and the byte size, kept on the preview's line. It
    /// yields to the preview (lower layout priority) so the preview truncates first.
    private var compactMetadata: some View {
        HStack(spacing: 4) {
            if let name = row.sourceAppName {
                Text(name)
                    .lineLimit(1)
                    .layoutPriority(-1)
                separatorDot
            }
            RelativeAgeText(capturedAt: row.lastSeenAt ?? row.capturedAt)
                .lineLimit(1)
                .foregroundStyle(.tertiary)
            separatorDot
            Text(byteSizePretty)
        }
        .font(.system(size: 10))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: true, vertical: false)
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
