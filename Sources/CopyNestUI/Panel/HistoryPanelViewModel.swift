// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import Combine
import CopyNestCore

@MainActor
public final class HistoryPanelViewModel: ObservableObject {
    @Published public var searchText: String = ""
    @Published public var activeFilter: CategoryFilter = .all
    @Published public var rows: [HistoryRow] = []
    @Published public var selectedID: UUID?
    @Published public var isMaskedForRecording: Bool = false
    @Published public var showsAccessibilityHint: Bool = false
    @Published public var cloudStatusText: String = "Synced"
    /// Which layout the panel renders: the wide-short quick strip or the full list.
    /// Default `.full` so a VM built without quick-strip (every test, and a
    /// non-quick-strip user) behaves exactly as today. Set from settings on every open
    /// (`requestOpen`) and live-snapped when the quick-strip toggle flips (see `settings`).
    @Published public var displayMode: PanelDisplayMode = .full
    /// View settings the panel renders from. The Settings View tab and the panel's
    /// own view-options popover both edit this; changes re-render the panel live.
    @Published public var settings: AppSettings {
        didSet {
            // Live-apply the quick-strip toggle: flipping it (popover or Settings) snaps
            // the OPEN panel to/from the strip in place; the app's $displayMode sub then
            // resizes the window. Only on a real change, so an expand-to-full this session
            // isn't undone by an unrelated settings edit (which leaves quickStripMode alone).
            if settings.quickStripMode != oldValue.quickStripMode {
                displayMode = settings.quickStripMode ? .strip : .full
            }
        }
    }

    private let query: HistoryQuery
    private let onClose: () -> Void
    /// Propagates a popover edit back to the app's single source of truth (persist +
    /// fan out). Defaulted to a no-op so tests can build a view model without it.
    private let onSettingsChange: (AppSettings) -> Void
    /// Asks the app to paste a row by id (the app owns decrypt + pasteboard + ⌘V).
    /// Args: row id, and whether to paste plain text only. No-op default for tests.
    private let onPaste: (UUID, Bool) -> Void
    /// Asks the app to pin/unpin a row. The app reads the row's current `pinned` and
    /// writes the negation (single writer), then refreshes the panel. No-op default.
    private let onPin: (UUID) -> Void
    /// Asks the app to delete a row. The app owns the store write + panel refresh.
    /// No-op default for tests.
    private let onDelete: (UUID) -> Void
    private var cancellables: Set<AnyCancellable> = []
    private var allRows: [HistoryRow] = []

    public init(
        query: HistoryQuery,
        settings: AppSettings = .default,
        onClose: @escaping () -> Void = {},
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in },
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in },
        onPin: @escaping (UUID) -> Void = { _ in },
        onDelete: @escaping (UUID) -> Void = { _ in }
    ) {
        self.query = query
        self.settings = settings
        self.onClose = onClose
        self.onSettingsChange = onSettingsChange
        self.onPaste = onPaste
        self.onPin = onPin
        self.onDelete = onDelete
        // Use the values the publishers deliver, never self.searchText / self.activeFilter.
        // @Published fires in willSet, so reading the property back here returns the OLD
        // value and the list lags one change behind (the category-pill "needs two clicks"
        // bug). searchText hid it only because its debounce defers the read past willSet.
        Publishers.CombineLatest($searchText.debounce(for: .milliseconds(120), scheduler: RunLoop.main),
                                 $activeFilter)
            .sink { [weak self] search, filter in self?.refilter(searchText: search, filter: filter) }
            .store(in: &cancellables)
    }

    /// Apply a view-settings change made in the panel popover: update the published
    /// value (re-renders the panel) and propagate to the app for persistence + sync
    /// with the Settings window. Use this for popover edits, not a direct assignment.
    public func setSettings(_ new: AppSettings) {
        settings = new
        onSettingsChange(new)
    }

    /// A binding the panel's view-options popover edits through, so writes route via
    /// `setSettings` (publish + propagate) rather than a raw `settings` assignment.
    public var settingsBinding: Binding<AppSettings> {
        Binding(get: { self.settings }, set: { self.setSettings($0) })
    }

    /// Paste the currently selected row. `asPlainText` maps to ⌥↩. No-op if nothing
    /// is selected (e.g. an empty list).
    public func pasteSelected(asPlainText: Bool) {
        guard let id = selectedID else { return }
        onPaste(id, asPlainText)
    }

    /// Paste the row at a zero-based position in the visible list (the quick-number
    /// keys). Out-of-range indices are ignored, so ⌘5 with four rows does nothing.
    public func pasteRow(at index: Int, asPlainText: Bool) {
        guard rows.indices.contains(index) else { return }
        onPaste(rows[index].id, asPlainText)
    }

    /// Paste a specific row by id (the inline Paste button). Routes through the same
    /// secure onPaste path as ↩ / quick numbers; the app decrypts, places, and hides.
    public func pasteRow(id: UUID, asPlainText: Bool) {
        onPaste(id, asPlainText)
    }

    /// The mode a fresh open (from closed) should start in: strip iff quick-strip is on.
    public func openModeForCurrentSettings() -> PanelDisplayMode {
        settings.quickStripMode ? .strip : .full
    }

    /// Open-from-closed: pick the mode from settings. The app calls this before show, so
    /// the panel re-derives its mode on every open rather than remembering a prior expand.
    public func requestOpen() {
        displayMode = openModeForCurrentSettings()
    }

    /// Strip → full expansion (the second ⌥⌘V while the strip is showing). Idempotent: a
    /// call on an already-full panel stays `.full`.
    public func expandToFull() {
        displayMode = .full
    }

    /// The first ≤ 9 rows, one per quick-number key, shown as the strip's cells. Pure
    /// slice of `rows`; the strip decides nothing from `row.preview`, only the index.
    public var stripRows: [HistoryRow] {
        Array(rows.prefix(QuickStripView.cellCount))
    }

    /// Toggle a row's pinned state. We pass only the id; the app reads the row's
    /// current `pinned` (single writer) and writes the negation. Does NOT close the
    /// panel, since the user often pins several in a row.
    public func togglePin(rowID: UUID) {
        onPin(rowID)
    }

    /// Delete a row. Instant and irreversible (no undo); the app does the store delete
    /// then reloads, which repoints the selection. Does NOT close the panel.
    public func delete(rowID: UUID) {
        onDelete(rowID)
    }

    /// What a click on the row BODY should do, given the view settings. Pastes only
    /// when paste-on-select is on AND the preview pane is off (a body click can't both
    /// paste and drive a master-detail preview). Otherwise it selects (today's
    /// behavior). Pure function of `settings`, so it unit-tests without a view.
    public func tapAction() -> RowTapAction {
        (settings.pasteOnSelect && !settings.previewPaneEnabled) ? .paste : .select
    }

    /// Reflect the outcome of an auto-paste attempt in the one-key-paste hint. `.notPermitted`
    /// (Accessibility missing) turns the hint on so the user learns why nothing pasted; a
    /// `.posted` success clears it. `.disabled` (auto-paste off) and `.eventCreationFailed`
    /// leave the hint as-is: neither is an Accessibility-grant problem.
    public func notePasteResult(_ result: AutoPasteResult) {
        switch result {
        case .notPermitted: showsAccessibilityHint = true
        case .posted: showsAccessibilityHint = false
        case .disabled, .eventCreationFailed: break
        }
    }

    public func onAppear() {
        Task { await reload() }
    }

    public func select(_ id: UUID) {
        selectedID = id
    }

    /// Move the selection by `offset` within the currently navigable rows, clamped to the
    /// ends (no wrap). The navigable set follows the layout: the full list navigates all
    /// `rows`, the strip navigates only its visible cells (`stripRows`, the first ≤9) so the
    /// selection can't run off into rows the strip doesn't render. No-op on an empty set;
    /// lands on the first item when nothing is selected yet. Pure → unit-tested.
    public func moveSelection(by offset: Int) {
        let navigable = displayMode == .strip ? stripRows : rows
        guard !navigable.isEmpty else { return }
        guard let current = navigable.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = navigable.first?.id
            return
        }
        let target = min(max(current + offset, 0), navigable.count - 1)
        selectedID = navigable[target].id
    }

    public func close() {
        onClose()
    }

    public func count(for filter: CategoryFilter) -> Int {
        guard let mapped = filter.primaryType else { return allRows.count }
        return allRows.filter { $0.primaryType == mapped }.count
    }

    public var totalBytesPretty: String {
        let total = rows.reduce(0) { $0 + $1.byteSize }
        return ByteSizeFormat.total.string(fromByteCount: Int64(total))
    }

    public func reload() async {
        do {
            allRows = try await query.recent(limit: 500)
            refilter()
        } catch {
            allRows = []
            rows = []
        }
    }

    /// Called from `reload()` (async, so the properties have settled) and from the
    /// Combine sink (which passes the delivered values to dodge the willSet staleness).
    private func refilter() {
        refilter(searchText: searchText, filter: activeFilter)
    }

    private func refilter(searchText: String, filter: CategoryFilter) {
        var working = allRows
        if let type = filter.primaryType {
            working = working.filter { $0.primaryType == type }
        }
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !needle.isEmpty {
            working = working.filter { row in
                row.preview.lowercased().contains(needle)
                || (row.sourceAppName?.lowercased().contains(needle) ?? false)
            }
        }
        rows = working
        // Keep a valid selection: if the previously selected row was filtered out
        // (or nothing was selected yet), fall back to the first visible row so
        // keyboard navigation/actions still have a target.
        if selectedID == nil || !working.contains(where: { $0.id == selectedID }) {
            selectedID = working.first?.id
        }
    }
}

/// What a body click on a row resolves to. `paste` only in the paste-on-select +
/// preview-off corner; `select` is today's default. See `tapAction()`.
public enum RowTapAction: Equatable {
    case select, paste
}

/// Which layout the panel renders. A view swap over the same VM, not a data path:
/// both modes read the same `rows`, the same masked `preview`, the same paste path.
public enum PanelDisplayMode: String, Equatable, Sendable {
    case strip, full
}

/// The on-screen text for a row's preview after the one mask gate runs. `.masked`
/// carries the block count so a caller can render `▓`; `.text` is the (already
/// length-capped) preview or "(empty)". Lets `maskedDisplay` be unit-tested.
public enum RowDisplayText: Equatable {
    case masked(count: Int)
    case text(String)
}

/// The single mask gate shared by the list row and the strip cell, so neither can
/// leak a masked secret with its own divergent `if`. A credential (whose preview is
/// empty because feature-01 never decrypts it), a redacted row, or recording-masked
/// mode yields `.masked`; otherwise the preview text. Pure → unit-testable.
public func maskedDisplay(for row: HistoryRow, isMasked: Bool) -> RowDisplayText {
    if isMasked || row.redacted || row.primaryType == .credential {
        return .masked(count: min(28, max(8, row.preview.count)))
    }
    return .text(row.preview.isEmpty ? "(empty)" : row.preview)
}

public enum CategoryFilter: String, CaseIterable, Identifiable {
    case all, text, link, image, code, credential
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "All"
        case .text: return "Text"
        case .link: return "Links"
        case .image: return "Images"
        case .code: return "Code"
        case .credential: return "Secrets"
        }
    }

    public var primaryType: PrimaryType? {
        switch self {
        case .all: return nil
        case .text: return .text
        case .link: return .link
        case .image: return .image
        case .code: return .code
        case .credential: return .credential
        }
    }
}
#endif
