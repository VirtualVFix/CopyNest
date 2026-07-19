// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import AppKit
import CopyNestCore

/// The master-detail right column (pane on) and the in-list peek body (pane off) both
/// render through this view. It reads NO content of its own and runs NO query: it shows
/// whatever `RowDisplayText` the `detailDisplay` shim returns (so a secret is the lock +
/// blocks, never plaintext) over a metadata block. nil detail -> a "No selection"
/// placeholder.
struct DetailPaneView: View {
    let detail: ItemDetail?
    /// Recording mask: when true the body masks regardless of type, exactly as the rows do.
    let isMaskedForRecording: Bool
    /// The master-detail column pins to `paneWidth`; the in-list peek (pane off) spans the
    /// single-column list, so it leaves the width to its container.
    var fixedPaneWidth: Bool = true
    /// Post-auth revealed plaintext for this detail (feature-05), or nil. Passed into
    /// `detailDisplay`'s sanctioned bypass slot; nil by default keeps masking.
    var revealedText: String? = nil
    /// feature-17: the same real-size/fragments/count triple the row shim takes, so the
    /// pane/peek renders identically to the list. All default to the conservative off/nil.
    var realSize: Bool = false
    var fragments: MaskFragments? = nil
    var realCount: Int? = nil

    var body: some View {
        Group {
            if let detail {
                content(for: detail)
            } else {
                placeholder
            }
        }
        .frame(width: fixedPaneWidth ? QuickStripView.paneWidth : nil)
    }

    private var placeholder: some View {
        VStack {
            Spacer()
            Text("No selection")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func content(for detail: ItemDetail) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            bodyArea(for: detail)
            Divider()
                .padding(.vertical, 8)
            DetailMetadataView(detail: detail)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    /// The body routes ONLY through `detailDisplay` (the one mask gate); a masked body
    /// gets the lock + caption, never `detail.body` directly.
    @ViewBuilder private func bodyArea(for detail: ItemDetail) -> some View {
        switch detailDisplay(for: detail, isMasked: isMaskedForRecording, revealedText: revealedText,
                             realSize: realSize, fragments: fragments, realCount: realCount) {
        case .masked(let spec):
            maskedBody(spec: spec)
        case .text(let text):
            textBody(text)
        case .image:
            imageBody(for: detail)
        }
    }

    /// The image preview. `detailDisplay` already cleared the mask gate, so the bytes are
    /// safe to read from `detail.body` here. Decode failure degrades to a caption, never a
    /// crash, matching the text path.
    @ViewBuilder private func imageBody(for detail: ItemDetail) -> some View {
        if case .image(let data) = detail.body, let nsImage = NSImage(data: data) {
            VStack(alignment: .leading, spacing: 6) {
                Text(detail.fileName ?? "Image")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
                ScrollView {
                    Image(nsImage: nsImage)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        } else {
            textBody("(image unreadable)")
        }
    }

    private func maskedBody(spec: MaskSpec) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: "lock.fill")
                Text("Hidden (credential)")
                    .font(.system(size: 12, weight: .medium))
            }
            .foregroundStyle(.secondary)
            MaskedBlocks(count: spec.bulletCount, head: spec.head, tail: spec.tail)
            // feature-17 R6.7: compensates for the glyph run being truncated at
            // HistoryQuery.previewCharBudget on a long secret; nil (real-size off, or no count)
            // renders nothing.
            if let line = secretCharCountLine(charCount: realCount, realSize: realSize) {
                Text(line)
                    .font(.system(size: 11))
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func textBody(_ text: String) -> some View {
        ScrollView {
            Text(text)
                .font(.system(size: 13))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The provenance block under the body: byte size, the format/UTI list, source app +
/// bundle, captured time (absolute), and TTL. Pulled out so `DetailPaneView.body` stays
/// inside the type-checker budget (ui-01's lesson).
private struct DetailMetadataView: View {
    let detail: ItemDetail

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(byteSizeLine)
            if !formatLine.isEmpty {
                Text(formatLine)
            }
            if let source = sourceLine {
                Text(source)
            }
            Text(capturedLine)
            if let expiresAt = detail.expiresAt {
                Text("TTL \(RelativeTimeFormat.remaining(until: expiresAt))")
            }
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var byteSizeLine: String {
        ByteSizeFormat.row.string(fromByteCount: Int64(detail.byteSize))
    }

    private var formatLine: String {
        detail.formats.map(\.uti).joined(separator: " + ")
    }

    private var sourceLine: String? {
        switch (detail.sourceAppName, detail.sourceBundleID) {
        case let (name?, bundle?): return "\(name) (\(bundle))"
        case let (name?, nil): return name
        case let (nil, bundle?): return bundle
        case (nil, nil): return nil
        }
    }

    private var capturedLine: String {
        DetailPaneView.capturedFormatter.string(from: detail.capturedAt)
    }
}

extension DetailPaneView {
    /// Absolute capture time, e.g. "2026-05-16 14:32:08". Static so it isn't re-allocated
    /// per render; `DateFormatter` is expensive to build.
    static let capturedFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return f
    }()
}
#endif
