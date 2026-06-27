// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// What the popover renders, assembled by AppDelegate from already-gated data: the most
/// recent visible row (its `preview` is already empty for a secret, the feature-01 gate),
/// the live recording-mask flag, and the menu-bar state. The popover decrypts NOTHING; it
/// only renders this value and sends actions up through onAction.
struct MenuBarPopoverModel: Equatable {
    var lastClip: HistoryRow?       // nil = empty history / fresh launch -> hide the last-clip block
    var isMaskedForRecording: Bool = false
    var paused: Bool = false
    var isLocked: Bool = false
    var itemCount: Int = 0
    var cloudStatusText: String = "Synced"  // stub today (feature-12 not built)
    var updateAvailable: Bool = false       // ui-10: there are notes the user hasn't seen
    // ui-18: the popover renders the Inbox slice (Active ∪ Snoozed ∪ Closed-this-session), the
    // session home a clicked/snoozed/closed notice persists in. `focusedNoticeID` is the
    // click->popover scroll/highlight target. Replaces ui-12's single `notice`.
    var inbox: [NoticeEntry] = []
    var focusedNoticeID: String? = nil
}

struct MenuBarPopoverContent: View {
    let model: MenuBarPopoverModel
    let onAction: (MenuBarController.Action) -> Void
    var onNoticeAction: (NoticeAction, UserNotice) -> Void = { _, _ in }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            // ui-18: the notice Inbox sits at the top so a red/amber badge is explained the moment
            // the user opens the popover. One card per inbox entry (snoozed/closed styled
            // distinctly by UserNoticeView), scrolled to the focused notice on a click->popover.
            // Metadata only, no clipboard content. Entries are already inside the popover, so their
            // body tap is inert (onOpen defaults to nil).
            if !model.inbox.isEmpty {
                ScrollViewReader { proxy in
                    VStack(alignment: .leading, spacing: 8) {
                        ForEach(model.inbox) { entry in
                            UserNoticeView(notice: entry.notice, state: entry.state, onAction: onNoticeAction)
                                .id(entry.id)
                        }
                    }
                    .onAppear {
                        if let id = model.focusedNoticeID { proxy.scrollTo(id, anchor: .center) }
                    }
                }
                Divider()
            }
            if let row = model.lastClip {
                lastClipRow(row)            // masked via maskedDisplay; one-tap Paste
                Divider()
            }
            quickRow                        // Pause · Lock · Settings (only here)
            Divider()
            Text("CopyNest · \(model.itemCount) items")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            commandRow("Open history…", systemImage: "clock", action: .openHistory)
            Divider()
            // iCloud line: cosmetic stub. feature-12 (CloudKit) is blocked; this renders
            // the VM's `cloudStatusText` ("Synced").
            Text("iCloud Sync: \(model.cloudStatusText)")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            // "What's New" is shown ONLY when there are unseen notes (ui-07 hidden-not-disabled,
            // now driven by ui-10's real flag instead of a hard-coded omission). It opens the
            // What's New window and clears once viewed.
            if model.updateAvailable {
                commandRow("What's New", systemImage: "sparkles", action: .whatsNew)
            }
            commandRow("About CopyNest", systemImage: "info.circle", action: .about)
            commandRow("Quit", systemImage: "power", action: .quit)
        }
        .padding(12)
        .frame(width: 300)
    }

    /// The last clip, masked-aware. The preview routes through the SHARED `maskedDisplay`
    /// gate (never a local if), so a credential/redacted last clip shows `▓` blocks (and a
    /// recording masks every clip) exactly like a panel row -- no plaintext leak on this new
    /// surface. The Paste button still works for a secret; it gates app-side (decision 3).
    @ViewBuilder private func lastClipRow(_ row: HistoryRow) -> some View {
        HStack(spacing: 8) {
            Image(systemName: row.primaryType.iconName)
                .foregroundStyle(row.primaryType.indicatorColor)
                .font(.system(size: 13))
            lastClipPreview(row)
            Spacer(minLength: 8)
            Button("Paste") { onAction(.pasteLastClip) }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
        }
    }

    @ViewBuilder private func lastClipPreview(_ row: HistoryRow) -> some View {
        switch maskedDisplay(for: row, isMasked: model.isMaskedForRecording) {
        case .masked(let count):
            MaskedBlocks(count: count, fontSize: 12)
        case .text(let preview):
            Text(preview)
                .lineLimit(2)
                .truncationMode(.tail)
                .font(.system(size: 12))
        case .image:
            // The row already draws the single type icon (lastClipRow). Show just the image's
            // name with extension here, no second photo glyph.
            Text(imageDisplayName(for: row))
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }

    private var quickRow: some View {
        HStack(spacing: 6) {
            Button(model.paused ? "Resume" : "Pause") { onAction(.togglePause) }
            Button("Lock") { onAction(.lockNow) }
            Button("Settings") { onAction(.openSettings) }
        }
        .controlSize(.small)
    }

    private func commandRow(_ title: String, systemImage: String, action: MenuBarController.Action) -> some View {
        Button { onAction(action) } label: {
            Label(title, systemImage: systemImage).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}
#endif
