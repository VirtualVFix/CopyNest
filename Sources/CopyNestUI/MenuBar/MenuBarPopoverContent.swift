// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

/// What the popover renders, assembled by AppDelegate from already-gated data: the most
/// recent visible rows (their `preview` is already empty for a secret, the feature-01 gate),
/// the live recording-mask flag, and the menu-bar state. The popover decrypts NOTHING; it
/// only renders this value and sends actions up through onAction.
struct MenuBarPopoverModel: Equatable {
    // Newest first, capped at AppSettings.menuRecentItemCount (0...25). Empty = hide the block.
    var recentClips: [HistoryRow] = []
    var isMaskedForRecording: Bool = false
    // feature-17 R7: the popover now follows the SAME mask rules as the panel (fragments are row
    // metadata, compatible with the popover's zero-decrypt posture). Conservative-by-default, fed
    // from `self.settings` on every refresh, same as `screenshotCaptureEnabled`.
    var secretMaskStyle: SecretMaskStyle = .hideAll
    var paused: Bool = false
    // The master "screenshot/image capture is on" state for the popover switch (bug G): fed as
    // `captureClipboardImages || screenshotAutoCaptureEnabled` on every popover open (refreshMenuBarCount
    // -> updateState), so the switch reflects whether ANY screenshot capture is active, not a stale value.
    var screenshotCaptureEnabled: Bool = false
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
    /// fix-10 (Decision 4): what the recent-clips block renders, exposed as a pure decision so
    /// the view's branch ORDER is unit-tested, not just review-verified (mirrors how `clipPreview`
    /// exposes its per-row decision through the shared `maskedDisplay`). Locked wins over "has
    /// clips": AppDelegate always feeds an empty `recentClips` while locked (`PopoverLockPolicy`
    /// zeroes the fetch), but the view itself must not trust that -- it never renders N rows,
    /// masked or not, while locked. One placeholder row instead, so a locked popover reads as
    /// "locked," never as a fresh, empty history.
    enum RecentBlockState: Equatable {
        case hidden
        case locked
        case clips([HistoryRow])
    }

    static func recentBlockState(for model: MenuBarPopoverModel) -> RecentBlockState {
        if model.isLocked { return .locked }
        if model.recentClips.isEmpty { return .hidden }
        return .clips(model.recentClips)
    }

    /// The locked placeholder row cannot paste (there is nothing decrypted to paste): its only
    /// affordance routes to the real auth gate, the same `.openHistory` the "Open history…"
    /// command row already sends.
    static let lockedPlaceholderAction: MenuBarController.Action = .openHistory

    /// fix-24: what the quick-row Lock/Unlock control renders and routes to, a pure decision
    /// (mirrors `recentBlockState`) so the branch is unit-tested, not just review-verified.
    /// Locked routes to the SAME `.openHistory` gate the locked placeholder row uses (fix-10):
    /// opening the panel while locked auto-fires `requestUnlock`, so there is no second,
    /// popover-local auth path to build or audit.
    struct LockControlSpec {
        let title: String
        let systemImage: String
        let action: MenuBarController.Action
    }

    static func lockControlSpec(for model: MenuBarPopoverModel) -> LockControlSpec {
        if model.isLocked {
            return LockControlSpec(title: "Unlock", systemImage: "lock.open.fill", action: .openHistory)
        }
        return LockControlSpec(title: "Lock", systemImage: "lock.fill", action: .lockNow)
    }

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
            switch Self.recentBlockState(for: model) {
            case .hidden:
                EmptyView()
            case .locked:
                lockedPlaceholderRow          // fix-10: one row, never N -- locked wins over clips
                Divider()
            case .clips(let rows):
                ForEach(rows) { row in
                    recentClipRow(row)        // masked via maskedDisplay; click the row to paste it
                }
                Divider()
            }
            quickRow                        // Pause · Lock · Settings (only here)
            screenshotCaptureRow            // ui-16: the folder-watch screenshot switch, one set with the quick row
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

    /// fix-10 (Decision 4): the ONE row a locked popover shows instead of clips. It carries no
    /// clip content (there is none to carry -- `recentClips` is fed empty while locked), so it
    /// cannot leak a preview; the whole row is a click target that routes to the real auth gate,
    /// distinct from `MaskedBlocks`, which is a masked CLIP, not a lock state.
    private var lockedPlaceholderRow: some View {
        Button { onAction(MenuBarPopoverContent.lockedPlaceholderAction) } label: {
            HStack(spacing: 8) {
                Image(systemName: "lock.fill").foregroundStyle(.secondary).font(.system(size: 13))
                Text("Locked, open history to unlock").font(.system(size: 12)).foregroundStyle(.secondary)
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    /// One recent clip as a click-to-paste row: type icon + masked-aware preview, the whole row is
    /// the hit target. The preview routes through the SHARED `maskedDisplay` gate (never a local if),
    /// so a credential/redacted clip shows masked bullets (and a recording masks every clip) exactly like
    /// a panel row -- no plaintext leak on this surface. Pasting routes the row's id up through
    /// `.pasteClip`, so AppDelegate re-gates it on a fresh snapshot before any secret is delivered.
    @ViewBuilder private func recentClipRow(_ row: HistoryRow) -> some View {
        Button { onAction(.pasteClip(row.id)) } label: {
            HStack(spacing: 8) {
                Image(systemName: row.primaryType.iconName)
                    .foregroundStyle(row.primaryType.indicatorColor)
                    .font(.system(size: 13))
                clipPreview(row)
                Spacer(minLength: 8)
            }
            .contentShape(Rectangle())   // the whole row is the click target, not just the text
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder private func clipPreview(_ row: HistoryRow) -> some View {
        // feature-17 R7: the popover renders through the SAME shim as the panel, fragments
        // included -- fragments are stored row metadata (not a decrypt), so this is compatible
        // with the popover's zero-decrypt-when-locked posture from fix-10 (a locked feed carries
        // no rows to begin with, via PopoverLockPolicy's LIMIT 0).
        switch maskedDisplay(
            for: row, isMasked: model.isMaskedForRecording,
            fragments: SecretMaskPolicy.renderFragments(
                style: model.secretMaskStyle, head: row.maskHead, tail: row.maskTail, charCount: row.charCount
            )
        ) {
        case .masked(let spec):
            MaskedBlocks(count: spec.bulletCount, head: spec.head, tail: spec.tail, fontSize: 12, lineLimit: 2)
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
        case .unreadable:
            Text("Can't read this item")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.tail)
        }
    }

    /// Pause · Lock · Settings. Per the design (ux-design.html `.qbtn`): each button takes an equal
    /// share of the full width (`flex: 1`) and stacks an icon over its label, which makes them several
    /// times taller than a plain text button. (Was a row of small text-only buttons hugging their
    /// labels.)
    private var quickRow: some View {
        let lockControl = Self.lockControlSpec(for: model)
        return HStack(spacing: 8) {
            quickButton(model.paused ? "Resume" : "Pause",
                        systemImage: model.paused ? "play.fill" : "pause.fill", action: .togglePause)
            quickButton(lockControl.title, systemImage: lockControl.systemImage, action: lockControl.action)
            quickButton("Settings", systemImage: "gearshape.fill", action: .openSettings)
        }
    }

    private func quickButton(_ title: String, systemImage: String, action: MenuBarController.Action) -> some View {
        Button { onAction(action) } label: {
            VStack(spacing: 5) {
                Image(systemName: systemImage).font(.system(size: 15))
                Text(title).font(.system(size: 11))
            }
            .frame(maxWidth: .infinity)   // each button shares the width equally (the design's flex:1)
            .padding(.vertical, 9)        // the extra height (icon-over-label column)
        }
        .buttonStyle(.bordered)
    }

    /// The master "capture screenshots & images" switch (bug G): turning it OFF stops screen capture
    /// entirely (clipboard images AND folder-watch), not just the folder path. A labeled macOS
    /// `.switch` per the design (icon + label on the left, switch on the right when full-width); the
    /// default green-on is the standard macOS switch color.
    private var screenshotCaptureRow: some View {
        Toggle(isOn: screenshotCaptureBinding) {
            Label("Capture screenshots", systemImage: "camera.viewfinder")
                .font(.system(size: 12))
                // The .switch style only shoves the control to the trailing edge when the LABEL
                // claims the width. Expanding the label (not the Toggle) is what right-aligns the
                // switch box while the icon+text stay leading, the macOS settings-row layout.
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }

    /// The switch's value. Get reads the live model (rebuilt per popover open and on every live
    /// re-feed); set routes the flip up through `onAction` so AppDelegate toggles the persisted
    /// capture settings via the same `update(settings:)` path (persist + watcher/coordinator re-feed
    /// + one settings log line per changed field, so clearing both gates at once logs two lines). The
    /// new bool is ignored: AppDelegate flips the persisted master and then re-feeds the open popover
    /// (`refreshMenuBarCount`), which rebuilds this content with the fresh state, so the switch can't
    /// drift even though the popover stays open. The popover never writes the setting itself. Exposed
    /// for the model test (the SwiftUI body is review-verified).
    var screenshotCaptureBinding: Binding<Bool> {
        Binding(
            get: { model.screenshotCaptureEnabled },
            set: { _ in onAction(.toggleScreenshotCapture) }
        )
    }

    private func commandRow(_ title: String, systemImage: String, action: MenuBarController.Action) -> some View {
        Button { onAction(action) } label: {
            Label(title, systemImage: systemImage).frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
    }
}
#endif
