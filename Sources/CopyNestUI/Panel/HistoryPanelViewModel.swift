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
    /// View settings the panel renders from. The Settings View tab and the panel's
    /// own view-options popover both edit this; changes re-render the panel live.
    @Published public var settings: AppSettings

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
        Publishers.CombineLatest($searchText.debounce(for: .milliseconds(120), scheduler: RunLoop.main),
                                 $activeFilter)
            .sink { [weak self] _, _ in self?.refilter() }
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

    public func onAppear() {
        Task { await reload() }
    }

    public func select(_ id: UUID) {
        selectedID = id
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

    private func refilter() {
        var working = allRows
        if let type = activeFilter.primaryType {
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
