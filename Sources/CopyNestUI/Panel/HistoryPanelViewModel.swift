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
    private var cancellables: Set<AnyCancellable> = []
    private var allRows: [HistoryRow] = []

    public init(
        query: HistoryQuery,
        settings: AppSettings = .default,
        onClose: @escaping () -> Void = {},
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in }
    ) {
        self.query = query
        self.settings = settings
        self.onClose = onClose
        self.onSettingsChange = onSettingsChange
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
