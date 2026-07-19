// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import AppKit
import CopyNestCore

public struct HistoryPanelView: View {
    @ObservedObject var viewModel: HistoryPanelViewModel
    @State private var showViewOptions = false
    @State private var keyMonitor: Any?
    /// The selected row's on-screen frame, fed by SelectedRowFrameKey, used only to
    /// place the ⌘. NSMenu. nil when no row is selected or the selected row is
    /// scrolled out of the lazy list; the presenter falls back to a header-relative point.
    @State private var selectedRowFrame: CGRect?

    public init(viewModel: HistoryPanelViewModel) {
        self.viewModel = viewModel
    }

    public var body: some View {
        // One hosting view, two layouts over the same VM. The key monitor and
        // onAppear/onDisappear live on the outer Group so they install once for the
        // panel's lifetime and survive a strip↔full mode flip (a re-run on every flip
        // would tear down and re-add the monitor).
        Group {
            if viewModel.isLocked {
                LockView(viewModel: viewModel)
                    .frame(width: fullLayoutSize.width, height: fullLayoutSize.height)
                    .background(.regularMaterial)
            } else {
                switch viewModel.displayMode {
                case .strip:
                    QuickStripView(viewModel: viewModel)
                case .full:
                    fullBody
                }
            }
        }
        .onAppear { viewModel.onAppear(); installKeyMonitor() }
        .onDisappear { removeKeyMonitor() }
        .onPreferenceChange(SelectedRowFrameKey.self) { selectedRowFrame = $0 }
    }

    private var fullBody: some View {
        VStack(spacing: 0) {
            searchHeader
            Divider()
            categoryPills
            Divider()
            if viewModel.isMaskedForRecording {
                MaskedRecordingBanner()
            }
            // ui-18: one banner per LISTED notice (Active ∪ Snoozed). A body tap opens the popover
            // focused on it; each banner's actions act on its own notice (per-notice dispatch).
            ForEach(viewModel.listedNotices) { notice in
                NoticeBanner(
                    notice: notice,
                    density: .compact,
                    onOpen: { [weak viewModel] in viewModel?.onNoticeOpen?(notice) },
                    onAction: { [weak viewModel] action, _ in viewModel?.onNoticeAction?(action, notice) }
                )
            }
            listArea
            Divider()
            footer
        }
        .frame(width: fullLayoutSize.width, height: fullLayoutSize.height)
        .background(.regularMaterial)
    }

    private var paneOn: Bool { viewModel.settings.previewPaneEnabled }

    /// The full-layout window size (ui-06): full alone, or full + the pane. The hosted
    /// frame for both the lock screen and `fullBody` reads this, and it stays in step
    /// with the AppKit window size, which derives from the same `QuickStripView` constants.
    private var fullLayoutSize: CGSize {
        paneOn ? QuickStripView.fullWithPaneSize : QuickStripView.fullSize
    }

    /// Pane on: the list and the detail pane side by side. Pane off: the list alone (the
    /// peek renders inline inside `rowList`).
    @ViewBuilder private var listArea: some View {
        if paneOn {
            HStack(spacing: 0) {
                rowList
                Divider()
                DetailPaneView(
                    detail: viewModel.detail,
                    isMaskedForRecording: viewModel.isMaskedForRecording,
                    revealedText: viewModel.detail.flatMap { viewModel.revealedContent[$0.id] },
                    realSize: viewModel.settings.showRealSecretSize,
                    fragments: viewModel.detailMaskFragments,
                    realCount: viewModel.detailRealCount
                )
            }
        } else {
            rowList
        }
    }

    /// Local key monitor for the panel's own key events. ↩ pastes the selected row,
    /// ⌥↩ pastes it as plain text. Scoped to `PanelWindow` so it never fires for the
    /// Settings window, and installed once (guarded) for the panel's lifetime.
    /// ui-02 extends this with the ⌘1-9 / bare-1-9 quick-number keys.
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            guard event.window is PanelWindow else { return event }
            // Read the Sendable primitives off the event before hopping isolation; the
            // non-Sendable NSEvent itself never crosses the MainActor boundary.
            let flags = event.modifierFlags
            let isOption = flags.contains(.option)

            // While locked the panel shows only LockView (no list, no text field): ⎋
            // closes, ↩ retries the unlock, every other key is inert so nothing reaches
            // the paste/peek handlers behind the lock screen.
            let locked = MainActor.assumeIsolated { viewModel.isLocked }
            if locked {
                if event.keyCode == 53 { MainActor.assumeIsolated { viewModel.close() }; return nil }
                if event.keyCode == 36 { MainActor.assumeIsolated { viewModel.requestUnlock() }; return nil }
                return event
            }

            if event.keyCode == 53 { // Escape -> close the panel (advertised in Settings)
                MainActor.assumeIsolated { viewModel.close() }
                return nil
            }

            // ⌥⌘↩ -> paste the selected row with the last-used transform (feature-06). Placed
            // BEFORE the bare Return handler so ⌥⌘↩ is not read as a plain ⌥↩ plain-text paste.
            // No-ops when there is no last transform this session.
            if event.keyCode == 36, flags.contains(.command), flags.contains(.option) {
                MainActor.assumeIsolated {
                    guard let last = viewModel.lastTransformID else { return }
                    viewModel.pasteSelected(asPlainText: false, transform: last)
                }
                return nil
            }

            if event.keyCode == 36 { // Return -> paste selected; ⌥↩ -> plain text
                MainActor.assumeIsolated { viewModel.pasteSelected(asPlainText: isOption) }
                return nil
            }

            // ⌘R reveals (or re-hides) the selected secret-shaped row, gated like the
            // inline eye. Placed before the digit handling so it never reads as a paste.
            if flags.contains(.command), event.charactersIgnoringModifiers == "r" {
                MainActor.assumeIsolated { viewModel.toggleReveal(rowID: viewModel.selectedID) }
                return nil
            }

            // ⌘. opens the action menu for the selected row (the keyboard mirror of ⌃click).
            // Sits in the unlocked section so the locked branch's pass-through keeps the
            // menu unreachable while locked.
            if flags.contains(.command), event.charactersIgnoringModifiers == "." {
                let window = event.window
                MainActor.assumeIsolated { presentActionMenu(in: window) }
                return nil
            }

            // Arrow navigation, axis matched to the layout: ↑/↓ in the full list, ←/→ in the
            // quick strip (ArrowNavigation maps the keycode per mode; nil = not our axis).
            let navigated = MainActor.assumeIsolated { () -> Bool in
                guard let offset = ArrowNavigation.selectionOffset(keyCode: event.keyCode, mode: viewModel.displayMode)
                else { return false }
                viewModel.moveSelection(by: offset)
                return true
            }
            if navigated { return nil }

            if event.keyCode == 49 { // Space -> peek; never steals a space mid-search
                let handled = MainActor.assumeIsolated { () -> Bool in
                    guard viewModel.displayMode == .full, viewModel.searchText.isEmpty
                    else { return false }                  // typing a query: Space types a space
                    viewModel.togglePeek()                 // no-ops when the pane is on
                    return true
                }
                if handled { return nil }
            }

            // Quick numbers: ⌘1-9 always; bare 1-9 only when search is empty (so a digit
            // can still start a search). Both paste the Nth visible row.
            if let digit = event.charactersIgnoringModifiers.flatMap({ Int($0) }), (1...9).contains(digit) {
                let isCommand = flags.contains(.command)
                let bare = flags.intersection([.command, .option, .control, .shift]).isEmpty
                let handled = MainActor.assumeIsolated { () -> Bool in
                    if isCommand {
                        viewModel.pasteRow(at: digit - 1, asPlainText: isOption)
                        return true
                    }
                    if bare && viewModel.searchText.isEmpty {
                        // Bare digit carries no modifier, so always a full-format paste
                        // (the plain-text variant is ⌥⌘-digit, handled above).
                        viewModel.pasteRow(at: digit - 1, asPlainText: false)
                        return true
                    }
                    return false
                }
                if handled { return nil }
            }
            return event
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
            self.keyMonitor = nil
        }
    }

    /// Pop the ⌘. menu for the selected row. Async dispatch lets the key-monitor
    /// closure return before NSMenu's tracking loop starts. Full mode only (the strip
    /// is the glance surface; see the plan's Non-goals).
    @MainActor private func presentActionMenu(in window: NSWindow?) {
        guard let window,
              !viewModel.isLocked,
              viewModel.displayMode == .full,
              let id = viewModel.selectedID,
              let row = viewModel.rows.first(where: { $0.id == id })
        else { return }
        let sections = RowMenuModel.sections(for: row, isLocked: viewModel.isLocked,
                                             transforms: viewModel.availableTransforms)
        let frame = selectedRowFrame
        DispatchQueue.main.async { [viewModel] in
            RowMenuPresenter.popUp(sections: sections, at: frame, in: window) { action in
                viewModel.performMenuAction(action, rowID: id)
            }
        }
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
            viewOptionsButton
            closeButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var viewOptionsButton: some View {
        Button { showViewOptions.toggle() } label: {
            Image(systemName: "slider.horizontal.3")
        }
        .buttonStyle(.borderless)
        .help("View options")
        .popover(isPresented: $showViewOptions, arrowEdge: .top) {
            viewOptionsPopover
        }
    }

    private var closeButton: some View {
        Button { viewModel.close() } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
    }

    /// Same controls as the Settings View tab, writing through the view model so a
    /// change here re-renders the panel immediately and propagates to the app.
    private var viewOptionsPopover: some View {
        Form {
            ViewSettingsControls(settings: viewModel.settingsBinding)
        }
        .padding(12)
        .frame(width: 280)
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
        // ScrollViewReader so ↑/↓ keyboard navigation can keep the selected row on screen
        // (the selection can otherwise move out of view in a long list).
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(Array(viewModel.rows.enumerated()), id: \.element.id) { index, row in
                        HistoryRowView(
                            row: row,
                            isSelected: viewModel.selectedID == row.id,
                            isMasked: viewModel.isMaskedForRecording,
                            density: viewModel.settings.rowDensity,
                            typeIndicator: viewModel.settings.typeIndicator,
                            quickNumber: index < 9 ? index + 1 : nil,
                            inlineActions: viewModel.settings.inlineActions,
                            revealedText: viewModel.revealedContent[row.id],
                            realSize: viewModel.settings.showRealSecretSize,
                            fragments: viewModel.rowMaskFragments(row),
                            onPasteRow: { viewModel.pasteRow(id: row.id, asPlainText: false) },
                            onPinRow: { viewModel.togglePin(rowID: row.id) },
                            onMoveToSecureRow: { viewModel.moveToSecure(rowID: row.id) },
                            onDeleteRow: { viewModel.delete(rowID: row.id) },
                            onToggleReveal: { viewModel.toggleReveal(rowID: row.id) },
                            searchNeedle: viewModel.searchText.trimmingCharacters(in: .whitespacesAndNewlines),
                            thumbnailProvider: { await viewModel.thumbnail(for: $0) }
                        )
                        .onTapGesture {
                            // A click on the row BODY: select today; paste-and-close only in
                            // the paste-on-select + preview-off corner (ui-05 makes it
                            // reachable). The inline buttons consume their own hits, so this
                            // never fires for a Paste/Pin/Delete press.
                            viewModel.tapAction() == .paste
                                ? viewModel.pasteRow(id: row.id, asPlainText: false)
                                : viewModel.select(row.id)
                        }
                        .contextMenu { RowContextMenuContent(row: row, viewModel: viewModel) }
                        .background(viewModel.selectedID == row.id ? Color.accentColor.opacity(0.12) : Color.clear)
                        // Track the selected row's frame so the ⌘. menu can pop at it. The
                        // GeometryReader renders only behind the selected row (one writer of
                        // the preference); the model and routing never depend on this frame.
                        .background(
                            viewModel.selectedID == row.id
                                ? GeometryReader { proxy in
                                    Color.clear.preference(key: SelectedRowFrameKey.self,
                                                           value: proxy.frame(in: .global))
                                  }
                                : nil
                        )
                        .id(row.id)
                        Divider()
                        // Pane-off Space peek: the same DetailPaneView, inline under its
                        // row. The detail?.id == row.id guard is belt-and-braces so a
                        // stale detail can never render under the wrong row.
                        if viewModel.peekedID == row.id, viewModel.detail?.id == row.id {
                            DetailPaneView(
                                detail: viewModel.detail,
                                isMaskedForRecording: viewModel.isMaskedForRecording,
                                fixedPaneWidth: false,
                                revealedText: viewModel.detail.flatMap { viewModel.revealedContent[$0.id] },
                                realSize: viewModel.settings.showRealSecretSize,
                                fragments: viewModel.detailMaskFragments,
                                realCount: viewModel.detailRealCount
                            )
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.secondary.opacity(0.06))
                            Divider()
                        }
                    }
                }
            }
            .onChange(of: viewModel.selectedID) { _, id in
                guard let id else { return }
                withAnimation(.easeInOut(duration: 0.12)) { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    // One-line footer (ui-02 minimal chrome): ↩ paste and ⌥↩ paste-as-text are now
    // discoverable from the row hints, so the footer keeps just the count, the ⌘.
    // actions affordance (wired in ui-07), the accessibility nudge, and sync status.
    private var footer: some View {
        HStack(spacing: 10) {
            Text("\(viewModel.rows.count) items · \(viewModel.totalBytesPretty)")
            Text("⌘. actions").foregroundStyle(.tertiary)
            Spacer()
            if viewModel.showsAccessibilityHint {
                Text("Enable one-key paste in Settings")
                    .foregroundStyle(.orange)
            }
            Text(viewModel.cloudStatusText)
        }
        .font(.system(size: 11))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 6)
    }
}

/// Carries the selected row's frame up to the view so the ⌘. menu can pop at it. Only
/// the selected row writes it (one source per change), so reduce keeps the first
/// non-nil; the menu's correctness never depends on the value (it falls back to a
/// header point), only its placement.
private struct SelectedRowFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = value ?? nextValue()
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
