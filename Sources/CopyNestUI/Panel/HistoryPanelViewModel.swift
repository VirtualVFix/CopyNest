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
    /// Schedules one MainActor action at a wall-clock date and returns a cancellation
    /// handle. Production wraps a sleeping Task (`systemExpiryScheduler`); tests inject
    /// a spy that records the date and fires on command, so no test ever sleeps.
    public typealias ExpiryReloadScheduler = @MainActor (
        _ fireAt: Date,
        _ action: @escaping @MainActor () async -> Void
    ) -> AnyCancellable

    @Published public var searchText: String = ""
    @Published public var activeFilter: CategoryFilter = .all
    @Published public var rows: [HistoryRow] = []
    @Published public var selectedID: UUID? {
        didSet {
            // Skip no-op re-assignments (refilter re-affirming the same selection, a
            // click on the already-selected row) so they don't close an open peek or
            // restart an in-flight detail load.
            guard oldValue != selectedID else { return }
            // Arrowing or clicking away closes a peek: Space is an explicit reveal each
            // time (the decided UX). One seam covers every selection writer.
            peekedID = nil
            refreshDetailForSelection()
        }
    }
    /// The row whose in-list peek is open (pane-off Space surface), or nil. Always nil or
    /// equal to `selectedID`: the `selectedID` didSet clears it on any real change, and
    /// `togglePeek` only ever sets it to the current selection.
    @Published public var peekedID: UUID?
    /// The loaded detail for the pane (or the open peek). In-memory plaintext for a
    /// non-secret row; nil when nothing is selected, the pane is off with no peek, or the
    /// selected row went away. Every close/flip/expiry path nils it.
    @Published public var detail: ItemDetail?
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
            // Live-apply the preview-pane toggle: the pane replaces (or removes) the peek
            // surface, and the detail follows. Guarded on a real change so the
            // update(settings:) push the app does on every settings write is a no-op
            // unless the flag actually flipped.
            if settings.previewPaneEnabled != oldValue.previewPaneEnabled {
                peekedID = nil
                refreshDetailForSelection()
            }
        }
    }

    private let query: HistoryQuery
    /// Clock seam. `reload()` passes this into `recent(now:)` so the expiry gate and
    /// the schedule derivation read the same instant; tests move it without sleeping.
    private let now: @MainActor () -> Date
    private let scheduleReload: ExpiryReloadScheduler
    /// The pending expiry reload, if any. Assigning a replacement (or nil) cancels the
    /// previous schedule via AnyCancellable's release-cancels semantics, which is the
    /// cancel-on-reschedule and cancel-on-hide rule in one mechanism.
    private var expiryReloadHandle: AnyCancellable?
    /// How far past the earliest expires_at the follow-up reload fires. The visibility
    /// gate is `expires_at >= now` (fix-02's boundary rule), so a reload at exactly
    /// expires_at would still see the row and re-schedule the same instant; landing
    /// 0.1 s past the boundary hides it on the first fire. Well inside the light plan's
    /// "within ~1 s" allowance. Internal so tests compute the expected date.
    static let expiryReloadSlack: TimeInterval = 0.1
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
    /// In-flight detail load. Internal, not private, so tests `await detailTask?.value`
    /// for determinism instead of sleeping (the fix-03 rule: no sleeps, no timeouts).
    var detailTask: Task<Void, Never>?

    /// `now` and `scheduleReload` are a pair: production uses the real clock for both
    /// (`{ Date() }` + `systemExpiryScheduler`), tests inject both (a mutable clock + a
    /// scheduler spy). Never inject one without the other, or the schedule date and the
    /// expiry gate read different clocks.
    public init(
        query: HistoryQuery,
        settings: AppSettings = .default,
        now: @escaping @MainActor () -> Date = { Date() },
        scheduleReload: @escaping ExpiryReloadScheduler = HistoryPanelViewModel.systemExpiryScheduler,
        onClose: @escaping () -> Void = {},
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in },
        onPaste: @escaping (UUID, Bool) -> Void = { _, _ in },
        onPin: @escaping (UUID) -> Void = { _ in },
        onDelete: @escaping (UUID) -> Void = { _ in }
    ) {
        self.query = query
        self.settings = settings
        self.now = now
        self.scheduleReload = scheduleReload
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

    /// Space. Peek is the pane-off surface: with the pane on, the detail is already
    /// visible, so this is a no-op. Opening loads the detail; closing drops it (no
    /// plaintext lingers in the published value behind a closed peek).
    public func togglePeek() {
        guard !settings.previewPaneEnabled else { return }
        if let id = peekedID, id == selectedID {
            peekedID = nil
            clearDetail()
            return
        }
        guard let id = selectedID else { return }   // empty list -> no-op
        peekedID = id
        loadDetail(for: id)
    }

    /// Drop any loaded detail and cancel an in-flight load, so no decrypted text sits in a
    /// published property nothing renders. Does NOT touch `peekedID`: the seam and
    /// `togglePeek` own that flag and clear it before they get here.
    private func clearDetail() {
        detailTask?.cancel()
        detail = nil
    }

    /// Pane on: (re)load the detail for the current selection. Pane off (and no peek,
    /// which the callers guarantee): drop it.
    private func refreshDetailForSelection() {
        guard settings.previewPaneEnabled, let id = selectedID else {
            clearDetail()
            return
        }
        loadDetail(for: id)
    }

    func loadDetail(for id: UUID) {
        detailTask?.cancel()
        detailTask = Task { [weak self] in
            guard let self else { return }
            // Same injected clock as reload() -> recent(now:), so the expiry gate and
            // the schedule derivation can never disagree about "now" (fix-03 rule).
            let loaded = try? await self.query.fullPreview(for: id, now: self.now())
            // Discard a stale result: the selection may have moved while the actor read
            // ran. Without this, a slow load for row A could land after the user arrowed
            // to row B and show A's content under B's highlight.
            guard !Task.isCancelled, self.selectedID == id else { return }
            self.detail = loaded
        }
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
            allRows = try await query.recent(limit: 500, now: now())
            refilter()
        } catch {
            allRows = []
            rows = []
        }
        scheduleExpiryReload()
    }

    /// After every reload: cancel any pending expiry reload and re-derive ONE follow-up
    /// at the earliest expires_at among the loaded UNPINNED rows. Pinned rows survive
    /// TTL by design (ui-03/fix-02) and never drive a schedule; nothing is scheduled
    /// when no unpinned row carries a TTL. Derived from allRows, not the filtered rows:
    /// a filtered-out row still feeds the category-pill counts (`count(for:)`), so its
    /// expiry also wants a reload.
    private func scheduleExpiryReload() {
        expiryReloadHandle = nil // cancel-on-reschedule
        guard let earliest = allRows.filter({ !$0.pinned }).compactMap(\.expiresAt).min()
        else { return }
        expiryReloadHandle = scheduleReload(earliest.addingTimeInterval(Self.expiryReloadSlack)) { [weak self] in
            // The query gate does the hiding; this only re-runs it. reload() then
            // re-derives the NEXT earliest expiry, so a panel left open walks each
            // TTL boundary with exactly one pending schedule at a time.
            await self?.reload()
        }
    }

    /// The app calls this when the panel window hides. Cancels the pending expiry
    /// reload so no timer survives a hidden panel; the next open's onAppear -> reload
    /// re-derives it from fresh rows. Idempotent.
    public func panelDidHide() {
        expiryReloadHandle = nil
    }

    /// Production scheduler: one cancellable Task that sleeps until `fireAt`, then runs
    /// the action on the MainActor. Cancellation (re-schedule or panel hide) aborts the
    /// sleep via CancellationError; a cancel that lands between sleep-end and the action
    /// is caught by the isCancelled check.
    @MainActor
    public static func systemExpiryScheduler(
        fireAt: Date,
        action: @escaping @MainActor () async -> Void
    ) -> AnyCancellable {
        let task = Task { @MainActor in
            let interval = fireAt.timeIntervalSinceNow
            if interval > 0 {
                do { try await Task.sleep(for: .seconds(interval)) } catch { return }
            }
            guard !Task.isCancelled else { return }
            await action()
        }
        return AnyCancellable { task.cancel() }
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

/// The detail counterpart of `maskedDisplay`: one routing for the pane and the peek,
/// so neither can leak with its own `if`. A masked body (the Core gate fired before
/// decrypt, so there is no content here at all) or recording-masked mode renders blocks.
/// The count is a CONSTANT: the detail must not leak any length signal for a secret (the
/// row clamps on its snippet; the detail has none to clamp on).
public func detailDisplay(for detail: ItemDetail, isMasked: Bool) -> RowDisplayText {
    if isMasked { return .masked(count: 12) }
    switch detail.body {
    case .masked: return .masked(count: 12)
    case .text(let text): return .text(text.isEmpty ? "(empty)" : text)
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
