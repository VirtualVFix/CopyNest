// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import CopyNestCore

// NoticeAction moved to CopyNestCore (feature-15) so UserNotice.actions can be computed there.

extension UserNotice {
    /// SF Symbol + accent for a notice, shared by the card and the banner. A notice carries
    /// metadata only, so these depend on `kind`, never on content.
    var iconName: String {
        switch kind {
        case .oversizedImageSkipped: return "exclamationmark.triangle.fill"
        case .clipboardCaptureFailed: return "xmark.octagon.fill"
        case .watchedFolderAccessLost: return "folder.badge.questionmark"
        case .clipboardAccessNeeded: return "hand.raised.fill"
        case .screenRecordingNeeded: return "record.circle.fill"
        case .settingsReset: return "arrow.counterclockwise.circle.fill"
        case .oversizedTextSkipped: return "exclamationmark.triangle.fill"
        case .decryptFailure: return "lock.trianglebadge.exclamationmark.fill"
        case .secureEnclaveFallback: return "lock.slash.fill"
        }
    }

    var accent: Color {
        severity == .permission ? .red : .orange
    }
}

/// The visual treatment for a notice action button, mapped purely from the data role
/// (`NoticeActionRole`). Kept as a small UI enum, not a raw SwiftUI style, so the mapping is
/// unit-testable headlessly; the view applies the matching style. Mirrors maskedDisplay ->
/// RowDisplayText: a pure decision the body renders, never a per-kind branch.
enum NoticeActionStyle: Equatable { case prominent, bordered, destructive, deemphasized }

func noticeActionStyle(for role: NoticeActionRole) -> NoticeActionStyle {
    switch role {
    case .primary:     return .prominent
    case .standard:    return .bordered
    case .destructive: return .destructive   // "Don't show again", "Turn off folder watching"
    case .cancel:      return .deemphasized   // "Later"
    }
}

/// Which density a surface renders notices at. `truncatesLabels` is the truncation decision the
/// views actually call: a compact surface (the panel banner) truncates a long label and leans on
/// the tooltip; the popover card has room for the full label. `NoticeActionButtons.label(for:)`
/// reads this exact property, so the unit test that pins it pins the render path too.
public enum NoticeSurfaceDensity: Equatable {
    case popover
    case compact
    public var truncatesLabels: Bool { self == .compact }
}

/// The per-action overlay ui-19 (Settings ▸ Logs) feeds the otherwise-unchanged action loop. A live
/// surface (popover card, panel banner) passes nothing, so every action stays `.enabled` and the
/// loop renders exactly as ui-18 shipped. The Logs feed it per descriptor so an already-taken action
/// reads disabled with its past-tense label, and an action that no longer applies dims out. Metadata
/// only: `label` is a fixed spelled-out string, `at` is a transition timestamp, never content.
public enum NoticeActionState: Equatable {
    case enabled                        // live + not used: the button dispatches, ui-18's behaviour
    case used(label: String, at: Date)  // already taken: disabled, a check + past-tense label + time
    case notApplicable                  // dimmed + disabled (resolved/closed, or no live notice)
}

/// The spelled-out past-tense label for an action the user already took, shown on the disabled
/// button in the Logs (mirrors `LogStore.actionMessage`, shorter for a button). Pure + total over
/// `NoticeAction`, so a new case must add a label here (the map test fails otherwise). Metadata only.
public func noticeActionPastTenseLabel(for action: NoticeAction) -> String {
    switch action {
    case .stopWatchingFolder:    return "You stopped watching"
    case .grantFolderAccess:     return "You granted access"
    case .disableFolderWatching: return "You turned off folder watching"
    case .disableCapture:        return "You disabled capture"
    case .raiseLimit:            return "You raised the limit"
    case .suppressAdvisory:      return "Muted"
    case .later:                 return "Snoozed"
    case .dismiss:               return "Closed"
    case .reviewPermissions:     return "Opened permissions"
    case .grantClipboardAccess:  return "Requested access"
    case .openScreenRecordingSettings: return "Opened settings"
    }
}

/// The affirmative action buttons for a notice, rendered generically from `notice.actions`
/// (feature-15 data). There is NO per-kind branch: a new kind surfaces its buttons by adding an
/// `actions` entry in Core, nothing here changes, and the data already omits the suppress
/// affordance for a permission kind, so "no Don't-show-again on a permission notice" needs no UI
/// `if`. The ✕ close is NOT in this loop: it is the universal `NoticeDismissButton` chrome, kept
/// separate so "Later" (a snooze in the row) stays distinct from "✕" (close). A `.compact` density
/// truncates labels where space is tight; the full label is always the tooltip, so a truncated
/// button still reveals itself on hover. Each button dispatches `(descriptor.id, notice)` so the
/// action acts on the specific notice it belongs to (ui-18 per-notice dispatch).
///
/// `actionState` (ui-19) overlays a per-action enabled/used/not-applicable state; it DEFAULTS to
/// `.enabled` so every existing call site (the live card + banner) renders unchanged.
struct NoticeActionButtons: View {
    let notice: UserNotice
    var density: NoticeSurfaceDensity = .popover
    var actionState: (NoticeAction) -> NoticeActionState = { _ in .enabled }
    let onAction: (NoticeAction, UserNotice) -> Void

    var body: some View {
        ForEach(notice.actions) { descriptor in
            actionButton(descriptor)
        }
    }

    @ViewBuilder private func actionButton(_ descriptor: NoticeActionDescriptor) -> some View {
        switch actionState(descriptor.id) {
        case .enabled:
            styledButton(descriptor, enabled: true) { label(for: descriptor) }
        case .used(let text, let at):
            styledButton(descriptor, enabled: false) { usedLabel(text, at: at) }
        case .notApplicable:
            styledButton(descriptor, enabled: false) { label(for: descriptor) }
                .opacity(0.38)
        }
    }

    /// One place applies the role->style map (unchanged) and the enabled state. A disabled button
    /// never dispatches; an enabled one fires `(descriptor.id, notice)` exactly as ui-18 did.
    @ViewBuilder
    private func styledButton<L: View>(
        _ descriptor: NoticeActionDescriptor, enabled: Bool, @ViewBuilder label: () -> L
    ) -> some View {
        let act: () -> Void = enabled ? { onAction(descriptor.id, notice) } : {}
        switch noticeActionStyle(for: descriptor.role) {
        case .prominent:
            Button(action: act, label: label).buttonStyle(.borderedProminent).help(descriptor.title).disabled(!enabled)
        case .bordered:
            Button(action: act, label: label).buttonStyle(.bordered).help(descriptor.title).disabled(!enabled)
        case .destructive:
            Button(role: .destructive, action: act, label: label).buttonStyle(.bordered).help(descriptor.title).disabled(!enabled)
        case .deemphasized:
            Button(role: .cancel, action: act, label: label).buttonStyle(.borderless).help(descriptor.title).disabled(!enabled)
        }
    }

    /// A compact surface truncates the tail (`Stop watching ScreenshotsArchive2024` -> `Stop
    /// watching Screensh…`) and relies on the `.help` tooltip; the popover renders the full label.
    /// A button is never wrapped or dropped, only truncated. The title is metadata only (a folder
    /// display name, a byte cap), never clipboard content.
    private func label(for descriptor: NoticeActionDescriptor) -> some View {
        Text(descriptor.title)
            .lineLimit(density.truncatesLabels ? 1 : nil)
            .truncationMode(.tail)
    }

    /// A used action's disabled label: a check + the spelled-out past tense + the time it happened
    /// ("✓ You stopped watching · 11:03"). The time is a transition timestamp, never content.
    private func usedLabel(_ text: String, at: Date) -> some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark")
            Text("\(text) · \(at.formatted(date: .omitted, time: .shortened))")
                .lineLimit(density.truncatesLabels ? 1 : nil)
                .truncationMode(.tail)
        }
    }
}

/// The trailing dismiss control shared by both surfaces. The ✕ closes the notice: it drops from
/// the menu + history (kept in the inbox this session) and re-triggers on the next post, never at
/// launch. It carries its notice so the close acts per-notice, like the action loop.
private struct NoticeDismissButton: View {
    let notice: UserNotice
    let onAction: (NoticeAction, UserNotice) -> Void
    var body: some View {
        Button { onAction(.dismiss, notice) } label: {
            Image(systemName: "xmark").font(.system(size: 10, weight: .bold))
        }
        .buttonStyle(.borderless)
        .help("Dismiss")
    }
}

/// A small "Snoozed"/"Closed" pill so an inbox entry's lifecycle state reads at a glance (active
/// entries show no pill). Metadata only.
private extension NoticeLifecycleState {
    var pillLabel: String? {
        switch self {
        case .active:  return nil
        case .snoozed: return "Snoozed"
        case .closed:  return "Closed"
        }
    }
}

/// The popover card / inbox-entry form. Metadata only: title + message + actions, no clipboard
/// content (so it needs no screen-capture exclusion). `state` drives the snoozed/closed pill +
/// dimming for an inbox entry; a body tap fires `onOpen` (nil for entries already inside the
/// popover, so their body is inert).
public struct UserNoticeView: View {
    let notice: UserNotice
    let state: NoticeLifecycleState
    let density: NoticeSurfaceDensity
    let onOpen: (() -> Void)?
    let onAction: (NoticeAction, UserNotice) -> Void

    public init(
        notice: UserNotice,
        state: NoticeLifecycleState = .active,
        density: NoticeSurfaceDensity = .popover,
        onOpen: (() -> Void)? = nil,
        onAction: @escaping (NoticeAction, UserNotice) -> Void
    ) {
        self.notice = notice
        self.state = state
        self.density = density
        self.onOpen = onOpen
        self.onAction = onAction
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image(systemName: notice.iconName).foregroundStyle(notice.accent)
                Text(notice.title).font(.system(size: 13, weight: .semibold))
                if let pill = state.pillLabel { StatePill(text: pill) }
                Spacer(minLength: 8)
                NoticeDismissButton(notice: notice, onAction: onAction)
            }
            Text(notice.message)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                NoticeActionButtons(notice: notice, density: density, onAction: onAction)
            }
            .controlSize(.small)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .opacity(state == .active ? 1.0 : 0.6)   // snoozed/closed read as past-tense
        // A body tap opens the popover focused on this notice WITHOUT changing its state (the
        // buttons + ✕ consume their own hits first). nil onOpen makes the body inert.
        .contentShape(Rectangle())
        .onTapGesture { onOpen?() }
    }
}

/// The lifecycle pill chrome (Snoozed/Closed). A plain rounded capsule; no content.
private struct StatePill: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 1)
            .background(Capsule().fill(.quaternary))
    }
}

/// The slim panel form, sitting above the row list (same slot shape as MaskedRecordingBanner). A
/// compact surface, so its action labels truncate + tooltip. A body tap fires `onOpen`.
struct NoticeBanner: View {
    let notice: UserNotice
    var density: NoticeSurfaceDensity = .compact
    var onOpen: (() -> Void)? = nil
    let onAction: (NoticeAction, UserNotice) -> Void
    @State private var showCard = false

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: notice.iconName).foregroundStyle(notice.accent)
            VStack(alignment: .leading, spacing: 1) {
                Text(notice.title)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(notice.accent)
                Text(notice.message)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
            }
            // The title/message region is the open target; the buttons + ✕ keep their own hits. A tap
            // logs the open (onOpen) and shows the full notice card in a popover anchored HERE, inside
            // the panel. Not the menu-bar popover, which opens at the status item away from the panel
            // and dismisses the floating panel.
            .contentShape(Rectangle())
            .onTapGesture { onOpen?(); showCard = true }
            .popover(isPresented: $showCard, arrowEdge: .top) {
                UserNoticeView(notice: notice, density: .popover, onAction: onAction)
                    .frame(width: 320)
            }
            Spacer(minLength: 8)
            HStack(spacing: 6) {
                NoticeActionButtons(notice: notice, density: density, onAction: onAction)
            }
            .controlSize(.small)
            NoticeDismissButton(notice: notice, onAction: onAction)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
        .background(notice.accent.opacity(0.08))
    }
}
#endif
