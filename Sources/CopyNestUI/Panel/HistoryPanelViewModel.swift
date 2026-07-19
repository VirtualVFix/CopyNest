// CopyNest: secure clipboard manager for macOS.
// Copyright (C) 2026 CopyNest.
// Licensed under the GNU GPL v3 or later; see the LICENSE file.
// SPDX-License-Identifier: GPL-3.0-or-later

#if canImport(SwiftUI)
import SwiftUI
import AppKit
import ImageIO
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
    /// The locked state: the app sets it on every open and on lockNow. While set, the
    /// panel renders only `LockView`, `onAppear` does not reload, and every VM action
    /// (reveal, paste, etc.) is a no-op. `setLocked(true)` always runs the full
    /// plaintext wipe, so "locked implies no plaintext in the VM" is one invariant.
    @Published public private(set) var isLocked: Bool = false
    /// True while a system auth prompt (reveal, gated paste/copy, or unlock) is in flight
    /// (fix-09 #3). `PanelWindow.suppressAutoHide` reads this so the auth sheet taking
    /// `NSApp.keyWindow` doesn't read as a click-away and close the panel out from under the
    /// prompt. Set and cleared ONLY by `authenticate(reason:)`, never elsewhere.
    @Published public private(set) var isAuthenticating: Bool = false
    /// Post-auth revealed plaintext, keyed by row id: THE only UI-layer home of a
    /// masked row's content. Populated exclusively by toggleReveal after the auth
    /// gate passes; cleared on every panel hide and lock; pruned on reload.
    @Published public private(set) var revealedContent: [UUID: String] = [:]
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
    /// fix-11 D7: on a false->true flip (recording starts), drop any already-revealed plaintext
    /// and cancel an in-flight reveal. The reveal guard (`!isMaskedForRecording`) only stops
    /// reveals that BEGIN during recording; one already past it, awaiting its decrypt, would
    /// otherwise land fresh plaintext into the slot after the flip. `detail` is intentionally
    /// NOT touched here: the render shims already mask it on-air (recording is an on-screen
    /// event, not a heap event), and the reveal slot is special only because it exists solely by
    /// explicit consent. Recording end changes nothing -- the user re-reveals with fresh consent.
    @Published public var isMaskedForRecording: Bool = false {
        didSet {
            guard isMaskedForRecording, !oldValue else { return }
            revealTask?.cancel()
            revealedContent = [:]
        }
    }
    /// ui-18: the Listed slice (Active ∪ Snoozed) shown as banners above the list, fed by an
    /// AppDelegate subscription to the NoticeCenter (like `isMaskedForRecording`). One banner per
    /// notice; empty = no banners. Replaces ui-12's single `notice`.
    @Published public var listedNotices: [UserNotice] = []
    @Published public var showsAccessibilityHint: Bool = false
    @Published public var cloudStatusText: String = "Synced"
    /// ui-18: forwards a SPECIFIC notice's banner action up to the AppDelegate's NoticeCenter
    /// handler (the same handler the menu-bar popover + fallback menu use). The notice is carried so
    /// Later/✕/suppress act per-banner. Set after construction in buildPanelIfNeeded.
    public var onNoticeAction: ((NoticeAction, UserNotice) -> Void)?
    /// ui-18: a click on a banner's body opens the menu-bar popover focused on that notice WITHOUT
    /// changing its state. AppDelegate maps this to `noteOpened` + `openPopover(focusing:)`.
    public var onNoticeOpen: ((UserNotice) -> Void)?
    /// The transforms the row menu offers (built-ins + enabled user scripts), handed in by the
    /// app from the TransformStore. Set once at init and read at menu-build time; not @Published
    /// because it never changes during a session (a future live-reload would add that).
    public private(set) var availableTransforms: [Transform] = []
    /// The most-recently-applied transform this session, for the ⌥⌘↩ "paste with last transform"
    /// hotkey. In-memory only (no persisted "last transform" in v1; see Non-goals). Cleared by
    /// the lock wipe like any session state.
    public private(set) var lastTransformID: TransformID?
    /// Which layout the panel renders: the wide-short quick strip or the full list.
    /// Default `.full` so a VM built without quick-strip (every test, and a
    /// non-quick-strip user) behaves exactly as today. Set from settings on every open
    /// (`requestOpen`) and live-snapped when the quick-strip toggle flips (see `settings`).
    @Published public var displayMode: PanelDisplayMode = .full
    /// View settings the panel renders from. The Settings View tab and the panel's
    /// own view-options popover both edit this; changes re-render the panel live.
    /// fix-11 review BLOCKER (finding 1): true from `panelDidHide` until the next open re-derives
    /// state (`requestOpen`/`onAppear`, `openPanel`'s two-call reopen sequence). Guards the two
    /// decrypt entry points (`loadDetail`, `refreshDetailForSelection`) so a Combine sink that
    /// fires AFTER hide -- `wipeTransientContent`'s `searchText = ""` re-arms the debounced
    /// `$searchText` sink, which widens back to `allRows` ~120 ms later -- cannot land a fresh
    /// decrypt into a hidden panel via the nil-selection fallback in `apply`. Keyed on
    /// hidden-ness, not on `detailTask` presence (finding 4 owns that), so a real reopen still
    /// re-derives the detail: reopen clears this BEFORE the reload runs.
    @Published public private(set) var isPanelHidden: Bool = false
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
    private let authGate: AuthGating?
    /// fix-11 review finding 2: how `toggleReveal` reads the bypass-mask content. Defaults to
    /// `query` itself (an `HistoryQuery` actor already conforms); tests inject a fake that parks
    /// the call to pin the post-decrypt re-check. See `RevealBypassing`.
    private let revealBypass: RevealBypassing
    /// feature-16 seam: the reveal logs a metadata-only "Revealed a credential" line (no content,
    /// no row id). Injected, defaulted nil, like the capture/watcher paths.
    private let appLog: AppLogging?
    /// App hook on a successful unlock: clear the re-auth flag, rebuild the index.
    private let onUnlock: () -> Void
    /// App hook when the idle timer fires against a hidden panel: lockNow(false).
    private let onIdleLock: () -> Void
    /// Awaitable handles, internal for tests (the fix-03 rule: no sleeps).
    var unlockTask: Task<Void, Never>?
    var revealTask: Task<Void, Never>?
    var pasteGateTask: Task<Void, Never>?
    /// The pending idle auto-lock, armed on hide, cancelled on open. Same
    /// release-cancels mechanism as expiryReloadHandle, same injected scheduler.
    private var idleLockHandle: AnyCancellable?
    private let onClose: () -> Void
    /// Propagates a popover edit back to the app's single source of truth (persist +
    /// fan out). Defaulted to a no-op so tests can build a view model without it.
    private let onSettingsChange: (AppSettings) -> Void
    /// Asks the app to paste a row by id (the app owns decrypt + pasteboard + ⌘V).
    /// Args: row id, whether to paste plain text only, and the transform to apply (nil = a plain
    /// paste, or a source-app rule the app decides; feature-06). No-op default for tests.
    private let onPaste: (UUID, Bool, TransformID?) -> Void
    /// Asks the app to pin/unpin a row. The app reads the row's current `pinned` and
    /// writes the negation (single writer), then refreshes the panel. No-op default.
    private let onPin: (UUID) -> Void
    /// Asks the app to delete a row. The app owns the store write + panel refresh.
    /// No-op default for tests.
    private let onDelete: (UUID) -> Void
    /// Asks the app to copy a row to the pasteboard WITHOUT pasting (ui-07). The app
    /// decrypts via pasteRequest and writes through the marker-stamping path. No-op
    /// default for tests.
    private let onCopy: (UUID) -> Void
    /// Asks the app to set (interval from now) or clear (nil) one row's TTL. The app
    /// owns the clock and the store write. No-op default for tests.
    private let onSetTTL: (UUID, TimeInterval?) -> Void
    /// Asks the app to reclassify a row to the Secrets category (feature-14). The app owns the
    /// store write, the credential-TTL recompute, the search-index drop, and the reload. No-op default.
    private let onMoveToSecure: (UUID) -> Void
    /// Opens a validated URL. Production: NSWorkspace. Tests inject a spy so no test
    /// ever launches a browser.
    private let urlOpener: @MainActor (URL) -> Void
    /// In-flight Open URL read. Internal for tests (fix-03 rule: await, never sleep).
    var openURLTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var allRows: [HistoryRow] = []

    /// The newest visible (non-expired) row's id, from the SAME snapshot `reload()` built.
    /// The menu-bar one-tap Paste resolves the last clip through this, not a second
    /// `recent` query, so the id and `deliverGated`'s secret-shape classification come from
    /// one `allRows` snapshot: a credential captured between two reads can't slip its paste
    /// past Touch ID. `allRows` is newest-first (`recent` order).
    public var newestRowID: UUID? { allRows.first?.id }
    /// In-flight detail load. Internal, not private, so tests `await detailTask?.value`
    /// for determinism instead of sleeping (the fix-03 rule: no sleeps, no timeouts).
    var detailTask: Task<Void, Never>?
    /// Decoded row thumbnails keyed by row id, so scrolling re-renders don't re-decrypt.
    /// NSCache bounds the count and evicts the least-useful entries under memory pressure on
    /// its own (no all-or-nothing clear), and is dropped by `wipeInMemoryPlaintext` (lock)
    /// like every other content holder.
    private let imageThumbnailCache: NSCache<NSUUID, NSImage> = {
        let cache = NSCache<NSUUID, NSImage>()
        cache.countLimit = 300
        return cache
    }()
    /// fix-11 D8: the in-memory FTS5 haystack (non-secret, mask-gated, 16 K/row) intentionally
    /// SURVIVES a plain hide -- only the needle (`searchText`, which may itself be a secret
    /// being typed) drops there. The haystack dies on lock (`lockNow` -> `searchIndex.wipe()`,
    /// rebuild gated behind auth).
    private let searchIndex: SearchIndexing?
    /// The search-matched superset of `rows` (category filter not yet applied);
    /// `count(for:)` reads it so the pills show live per-category counts of the
    /// MATCHED set while searching. Equal to allRows when the search is empty.
    private var searchMatchedRows: [HistoryRow] = []
    /// In-flight index query. Internal, not private, so tests `await searchTask?.value`
    /// for determinism instead of sleeping (the fix-03 rule: no sleeps, no timeouts).
    var searchTask: Task<Void, Never>?

    /// `now` and `scheduleReload` are a pair: production uses the real clock for both
    /// (`{ Date() }` + `systemExpiryScheduler`), tests inject both (a mutable clock + a
    /// scheduler spy). Never inject one without the other, or the schedule date and the
    /// expiry gate read different clocks.
    public init(
        query: HistoryQuery,
        settings: AppSettings = .default,
        now: @escaping @MainActor () -> Date = { Date() },
        scheduleReload: @escaping ExpiryReloadScheduler = HistoryPanelViewModel.systemExpiryScheduler,
        searchIndex: SearchIndexing? = nil,
        authGate: AuthGating? = nil,
        revealBypass: RevealBypassing? = nil,
        onClose: @escaping () -> Void = {},
        onSettingsChange: @escaping (AppSettings) -> Void = { _ in },
        onPaste: @escaping (UUID, Bool, TransformID?) -> Void = { _, _, _ in },
        onPin: @escaping (UUID) -> Void = { _ in },
        onDelete: @escaping (UUID) -> Void = { _ in },
        onCopy: @escaping (UUID) -> Void = { _ in },
        onSetTTL: @escaping (UUID, TimeInterval?) -> Void = { _, _ in },
        onMoveToSecure: @escaping (UUID) -> Void = { _ in },
        urlOpener: @escaping @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) },
        availableTransforms: [Transform] = [],
        onUnlock: @escaping () -> Void = {},
        onIdleLock: @escaping () -> Void = {},
        appLog: AppLogging? = nil
    ) {
        self.appLog = appLog
        self.query = query
        self.settings = settings
        self.now = now
        self.scheduleReload = scheduleReload
        self.searchIndex = searchIndex
        self.authGate = authGate
        self.revealBypass = revealBypass ?? query
        self.onClose = onClose
        self.onSettingsChange = onSettingsChange
        self.onPaste = onPaste
        self.onPin = onPin
        self.onDelete = onDelete
        self.onCopy = onCopy
        self.onSetTTL = onSetTTL
        self.onMoveToSecure = onMoveToSecure
        self.urlOpener = urlOpener
        self.availableTransforms = availableTransforms
        self.onUnlock = onUnlock
        self.onIdleLock = onIdleLock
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

    /// Paste the currently selected row. `asPlainText` maps to ⌥↩. `transform` carries the
    /// ⌥⌘↩ "last transform" id (nil for a plain ↩/⌥↩). No-op if nothing is selected.
    public func pasteSelected(asPlainText: Bool, transform: TransformID? = nil) {
        guard let id = selectedID else { return }
        requestPaste(id: id, asPlainText: asPlainText, transform: transform)
    }

    /// Paste the row at a zero-based position in the visible list (the quick-number
    /// keys). Out-of-range indices are ignored, so ⌘5 with four rows does nothing.
    public func pasteRow(at index: Int, asPlainText: Bool) {
        guard rows.indices.contains(index) else { return }
        requestPaste(id: rows[index].id, asPlainText: asPlainText)
    }

    /// Paste a specific row by id (the inline Paste button). Routes through the same
    /// secure path as ↩ / quick numbers; the app decrypts, places, and hides.
    public func pasteRow(id: UUID, asPlainText: Bool) {
        requestPaste(id: id, asPlainText: asPlainText)
    }

    /// THE paste chokepoint: ↩, ⌥↩, ⌘1-9, bare digits, the inline button, the strip
    /// cell, and paste-on-select all funnel here (they already converge on the three
    /// paste* methods; those now call this). A secret-shaped row with the credential
    /// gate on must pass auth before onPaste fires; a row revealed this session is
    /// pre-authed (revealedContent[id] is the proof of a seconds-old grant). Closes
    /// the infra-02 deferral of Touch-ID-gated credential paste.
    private func requestPaste(id: UUID, asPlainText: Bool, transform: TransformID? = nil) {
        deliverGated(id: id, reason: "paste a stored credential") { [weak self] in
            self?.onPaste(id, asPlainText, transform)
        }
    }

    /// "Copy without pasting" (ui-07): place the row's full content on the pasteboard
    /// with NO synthesized ⌘V. A copy of a credential is exactly as sensitive as a paste
    /// (same plaintext, same system pasteboard), so it shares the SAME gate funnel:
    /// secret-shaped + gate on -> auth first; revealed row -> no second prompt; nil gate
    /// fails closed. The app side stamps ConcealedType via the shared write path.
    public func copyRow(id: UUID) {
        deliverGated(id: id, reason: "copy a stored credential") { [weak self] in
            self?.onCopy(id)
        }
    }

    /// "Paste with transform" (the ui-07 menu entry + ⌥⌘↩). Records the pick as the session's
    /// last transform (for ⌥⌘↩), then funnels through the same gated path as a plain paste. A
    /// concealed row never reaches a transform app-side, and the menu also never offers this
    /// entry for a secret-shaped row, so a credential cannot be transformed.
    public func pasteWithTransform(rowID: UUID, transform: TransformID) {
        lastTransformID = transform
        requestPaste(id: rowID, asPlainText: false, transform: transform)
    }

    /// The one content-delivery gate (feature-05's requestPaste, generalized for ui-07's
    /// copy). Non-secret rows, gate-off, and already-revealed rows deliver synchronously,
    /// byte-identical to the pre-refactor paste behavior. pasteGateTask is shared by
    /// paste and copy on purpose: one auth prompt in flight at a time.
    private func deliverGated(id: UUID, reason: String, deliver: @escaping @MainActor () -> Void) {
        guard !isLocked else { return }
        let secretShaped = allRows.first { $0.id == id }.map(isSecretShaped) ?? false
        guard settings.requireTouchIDForCredentials, secretShaped, revealedContent[id] == nil else {
            deliver()  // non-secret, gate off, or already revealed: as today
            return
        }
        pasteGateTask?.cancel()
        pasteGateTask = Task { [weak self] in
            guard let self else { return }
            guard await self.authenticate(reason: reason),  // fail closed for secrets
                  !Task.isCancelled, !self.isLocked
            else { return }
            deliver()
        }
    }

    /// fix-11 Fable re-review MINOR: `AppDelegate.buildPanelIfNeeded` calls this once, right
    /// after construction, for every VM it builds -- including the headless one-tap-paste path
    /// (`pasteClip`) that calls `reload()` without ever showing the panel. Without it, a fresh
    /// VM's `isPanelHidden` defaults false, so `apply`'s nil-selection fallback on that first
    /// `reload()` would decrypt the newest row's detail into a panel nothing ever displays. Kept
    /// separate from `isPanelHidden`'s declaration-time default (rather than defaulting it to
    /// true there) because a large slice of the VM's own unit tests construct a VM directly and
    /// assert on `reload()`-driven detail load without simulating an open -- flipping the default
    /// would defeat that whole test class rather than fixing the one caller that actually skips
    /// the open. `requestOpen()`/`onAppear()` -- always called before any REAL show -- clear the
    /// flag immediately after, so this only ever gates the never-shown case.
    public func markNeverOpened() {
        isPanelHidden = true
    }

    /// The mode a fresh open (from closed) should start in: strip iff quick-strip is on.
    public func openModeForCurrentSettings() -> PanelDisplayMode {
        settings.quickStripMode ? .strip : .full
    }

    /// Open-from-closed: a locked panel always presents the lock screen in the full
    /// layout (the strip never renders locked cells); otherwise pick the mode from
    /// settings. The app calls this before show, so the panel re-derives its mode on
    /// every open rather than remembering a prior expand. Unlock restores the settings
    /// mode via requestUnlock.
    ///
    /// fix-11 review finding 1: also clears `isPanelHidden`. `openPanel` calls this BEFORE
    /// `onAppear()` (whose `reload()` is the re-derive finding 4 depends on), so clearing here
    /// guarantees the flag is already false by the time that reload runs. `onAppear` clears it
    /// too, so either reopen entry point alone is enough (a test, or a future caller, may drive
    /// only one of the two).
    public func requestOpen() {
        displayMode = isLocked ? .full : openModeForCurrentSettings()
        isPanelHidden = false
    }

    /// The app sets the lock state on EVERY open and on lockNow. Locking wipes:
    /// "locked implies no plaintext in the VM" is the invariant the tests assert, so
    /// a panel that opens locked cannot hold last session's rows behind the lock
    /// screen. Unlocking only clears the flag; requestUnlock owns the reload.
    public func setLocked(_ locked: Bool) {
        isLocked = locked
        guard locked else { return }
        idleLockHandle = nil          // already locked; nothing left for the timer to wipe
        wipeInMemoryPlaintext()
    }

    /// fix-11 D4: cancels every task that could still land plaintext into a wiped surface,
    /// THEN drops the transient content holders. Shared by hide (`panelDidHide`) and lock
    /// (`wipeInMemoryPlaintext`); the row arrays and `lastTransformID` are NOT here -- hide
    /// deliberately keeps them (Decision 5), only lock wipes them.
    ///
    /// fix-11 review finding 4: cancelling `detailTask` is not enough -- it must also be NILED,
    /// or `reloadClearedOpenDetail`'s `detailTask == nil` guard sees the stale (cancelled but
    /// non-nil) handle on the next reload and refuses to re-derive the detail, leaving a pane-on
    /// reopen blank until the selection moves. Paired with finding 1's `isPanelHidden` guard on
    /// `loadDetail`, so nil-ing this here cannot let a hidden-panel reload decrypt early: the
    /// guard is keyed on hidden-ness, not on this handle.
    private func wipeTransientContent() {
        detailTask?.cancel()
        detailTask = nil
        searchTask?.cancel()
        revealTask?.cancel()
        openURLTask?.cancel()
        pasteGateTask?.cancel()
        detail = nil
        peekedID = nil
        revealedContent = [:]
        searchText = ""               // a typed needle can itself be sensitive (feature-03 rule)
        imageThumbnailCache.removeAllObjects()
    }

    /// Every in-memory plaintext holder the VM owns, dropped in one place (the feature-05 wipe
    /// list, extended by fix-11 D4): `wipeTransientContent()` plus the lock-only extras -- the
    /// row arrays (mask-gated previews, kept on a plain hide per Decision 5, but not through a
    /// lock), the pending unlock task, the selection, and the session's last-used transform.
    private func wipeInMemoryPlaintext() {
        wipeTransientContent()
        unlockTask?.cancel(); unlockTask = nil   // a resolving gate must not unlock a wiped panel
        allRows = []
        rows = []
        searchMatchedRows = []
        selectedID = nil
        lastTransformID = nil         // session state: the ⌥⌘↩ memory drops on lock like the rest
    }

    /// How many `authenticate` calls are currently in flight. revealTask/pasteGateTask/
    /// unlockTask are separate slots, and a cancelled task stays parked in `await
    /// gate.authenticate` (LAContext ignores Swift cancellation), so two prompts CAN overlap.
    /// A plain boolean would let the first call's `defer` clear `isAuthenticating` while the
    /// second's sheet is still up, losing the resignKey auto-hide veto mid-auth; the depth
    /// counter keeps the flag true until every in-flight call has resolved.
    private var authDepth = 0

    /// THE seam every `authGate.authenticate` call goes through (fix-09 #3): reveal, the
    /// gated paste/copy, and unlock all share it, so none can forget to flip the flag and
    /// silently reopen the close-on-auth bug. `isAuthenticating` is set before the prompt and
    /// cleared in a `defer`, so it resets on every path the awaited call returns by (success,
    /// failure, or the caller being cancelled mid-await). A nil gate fails closed without ever
    /// touching the flag or the depth counter: no gate means no prompt is shown, so there is
    /// nothing to keep open for.
    private func authenticate(reason: String) async -> Bool {
        guard let gate = authGate else { return false }
        authDepth += 1
        isAuthenticating = true
        defer {
            authDepth -= 1
            isAuthenticating = authDepth > 0
        }
        return await gate.authenticate(reason: reason)
    }

    /// Run the auth gate and unlock on success. One attempt in flight at a time (a
    /// second ⌥⌘V while the system sheet is up must not stack prompts). Failure or
    /// cancel keeps the lock screen; the Unlock button retries; nil gate fails closed.
    public func requestUnlock() {
        guard isLocked, unlockTask == nil else { return }
        unlockTask = Task { [weak self] in
            defer { self?.unlockTask = nil }
            guard let self else { return }
            guard await self.authenticate(reason: "unlock your clipboard history"),
                  !Task.isCancelled
            else { return }
            self.isLocked = false
            self.displayMode = self.openModeForCurrentSettings()
            self.onUnlock()           // app: clear mustAuthenticateOnOpen, rebuild the index
            await self.reload()
        }
    }

    /// The eye / ⌘R. Hide is instant and unprompted (re-concealing needs no proof).
    /// Reveal: only for a masked-shape row, gated by requireTouchIDForCredentials
    /// (default on; off means the explicit eye click is the consent), then the ONE
    /// sanctioned bypass read. Auth strictly precedes the decrypt: on a failed or
    /// cancelled gate the query is never reached.
    public func toggleReveal(rowID: UUID?) {
        guard !isLocked, let id = rowID else { return }
        if revealedContent[id] != nil {
            revealedContent[id] = nil
            select(id)                // focus follows the row being re-masked (fix-09 follow-up)
            return
        }
        guard let row = allRows.first(where: { $0.id == id }), isSecretShaped(row)
        else { return }               // non-secret rows have nothing to reveal
        // Focus follows the eye press at once (not after auth), so the row highlights while the
        // auth sheet is up. View state only: the selection's detail loads through the masked
        // Core gate, so selecting a secret never decrypts anything.
        select(id)
        revealTask?.cancel()
        revealTask = Task { [weak self] in
            guard let self else { return }
            if self.settings.requireTouchIDForCredentials {
                guard await self.authenticate(reason: "reveal a stored credential")
                else { return }       // fail closed; revealedContent stays empty
            }
            // fix-11 D7: refuse to store fresh plaintext when a recording is active. The didSet
            // cancels a reveal that was in flight when recording STARTED, but a reveal begun AFTER
            // it started (the eye/⌘R stay live during a recording) sees no flip, so this guard --
            // checked before the decrypt, mirroring `!self.isLocked` -- is what keeps the slot empty
            // and prevents the secret re-appearing on screen the instant recording ends.
            guard !Task.isCancelled, !self.isLocked, !self.isMaskedForRecording,
                  let text = try? await self.revealBypass.revealContentBypassingMask(for: id, now: self.now()),
                  !text.isEmpty
            else { return }
            // fix-11 review finding 2: re-check the SAME three conditions again, immediately
            // before the store and main-actor-synchronous with it. The guard above runs BEFORE
            // the decrypt suspends; a lock, a recording start, or a hide can land while it's
            // parked in the actor's DB read, and without this second check the resumed
            // continuation would store fresh plaintext into a slot the intervening state change
            // was supposed to keep empty (mirrors the post-await `!Task.isCancelled, !self.isLocked`
            // re-check `openLinkRow` already does after ITS decrypt).
            guard !Task.isCancelled, !self.isLocked, !self.isMaskedForRecording else { return }
            // fix-09 #4: one secret revealed at a time -- an overwrite, not an additive insert,
            // so revealing a second secret re-masks whatever was showing before it.
            self.revealedContent = [id: text]
            // Metadata-only security line (feature-16): the sanctioned reveal happened. No content,
            // no row id, no length - the fact of the reveal is the whole record.
            self.appLog?.info("security", "Revealed a credential")
        }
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

    /// "Set TTL": forward the choice's interval (nil = keep forever) to the app, which
    /// owns the clock and the store write (the ui-03 pin/delete pattern). Counted from
    /// NOW by the app; see the plan's decision 5.
    func setTTL(rowID: UUID, choice: RowMenuTTL) {
        guard !isLocked else { return }
        onSetTTL(rowID, choice.interval)
    }

    /// "Move to Secure": escalate a row to the Secrets category in place (feature-14). One-way, so a
    /// no-op on a row that is already `.credential`; also a no-op when locked or when the id is gone.
    /// The app owns the store write, the search-index drop, and the reload (which re-fetches the row
    /// masked). Clearing `revealedContent[rowID]` here re-masks a row
    /// the user had revealed at once, rather than waiting for the next hide/lock. When the row's detail
    /// is the one on screen (pane selection or an open peek), drop it at once too: the detail follows
    /// `selectedID`, which does not change on an in-place escalation, so the cached plaintext body
    /// would otherwise keep rendering until the selection moved. The post-reload re-derive then loads
    /// the now-masked detail (see `reloadClearedOpenDetail`).
    public func moveToSecure(rowID: UUID) {
        guard !isLocked,
              let row = allRows.first(where: { $0.id == rowID }),
              row.primaryType != .credential
        else { return }
        revealedContent[rowID] = nil
        // Drop the row's decoded thumbnail too: it's plaintext keyed by id, and once the row is a
        // secret `thumbnail(for:)` won't serve it, so the cached bytes would just linger until lock.
        // Symmetric with the revealed/detail cleanup below (CLAUDE.md §6: no plaintext cache for secrets).
        imageThumbnailCache.removeObject(forKey: rowID as NSUUID)
        if selectedID == rowID || peekedID == rowID {
            detailTask?.cancel()
            detailTask = nil
            detail = nil
        }
        // ui-17 filter-follow: keep the just-secured row on screen. Past the guard, so only a real
        // escalation moves the filter. From a specific non-Secrets category the reload would re-file
        // the row under Secrets and the current filter would hide it, so switch to the Secrets pill;
        // from All (still visible) or Secrets (where it lands) leave the filter alone. A pure
        // view-state change: it only re-selects which rows show, never reveals masked content.
        if activeFilter != .all && activeFilter != .credential {
            activeFilter = .credential
        }
        onMoveToSecure(rowID)
    }

    /// "Never capture from X": the menu click is the consent (user-initiated, reversible
    /// in Settings -> Capture). Writes through setSettings so the change publishes,
    /// persists, and reaches the live CaptureCoordinator via update(settings:), all
    /// existing plumbing. Blocks FUTURE captures only; rows already stored stay.
    public func neverCaptureFrom(rowID: UUID) {
        guard !isLocked,
              let bundleID = allRows.first(where: { $0.id == rowID })?.sourceBundleID
        else { return }
        var updated = settings
        updated.deniedBundleIDs.insert(bundleID)
        setSettings(updated)
    }

    /// "Show details": pane on -> selecting IS showing (the pane follows selectedID);
    /// pane off -> select and open the peek. Idempotent, unlike Space's toggle: invoking
    /// it on an already-peeked row keeps the peek open.
    public func showDetails(rowID: UUID) {
        guard !isLocked, allRows.contains(where: { $0.id == rowID }) else { return }
        select(rowID)
        if !settings.previewPaneEnabled, peekedID != rowID {
            peekedID = rowID
            loadDetail(for: rowID)
        }
    }

    /// "Open URL" (link rows only). The read reuses fullPreview, which carries BOTH
    /// gates (expiry, then mask before any decrypt), so an expired or secret-shaped row
    /// yields nothing even if the menu raced a state change. http/https only: a
    /// clipboard string must never fire arbitrary URL-scheme handlers. Opens, then
    /// closes the panel (the browser takes focus anyway). The URL is never logged.
    public func openLinkRow(id: UUID) {
        guard !isLocked,
              let row = allRows.first(where: { $0.id == id }),
              row.primaryType == .link, !isSecretShaped(row)
        else { return }
        openURLTask?.cancel()
        openURLTask = Task { [weak self] in
            guard let self else { return }
            guard let detail = try? await self.query.fullPreview(for: id, now: self.now()),
                  case .text(let text) = detail.body,
                  !Task.isCancelled, !self.isLocked,
                  let url = Self.openableURL(from: text)
            else { return }
            self.urlOpener(url)
            self.close()
        }
    }

    /// Pure and unit-tested: trim, parse, allow only http/https.
    static func openableURL(from text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed),
              let scheme = url.scheme?.lowercased(),
              scheme == "http" || scheme == "https"
        else { return nil }
        return url
    }

    /// The single dispatch for both menu surfaces (.contextMenu and the ⌘. NSMenu).
    func performMenuAction(_ action: RowMenuAction, rowID: UUID) {
        guard !isLocked else { return }
        switch action {
        case .paste: pasteRow(id: rowID, asPlainText: false)
        case .pastePlainText: pasteRow(id: rowID, asPlainText: true)
        case .copyWithoutPasting: copyRow(id: rowID)
        case .togglePin: togglePin(rowID: rowID)
        case .setTTL(let choice): setTTL(rowID: rowID, choice: choice)
        case .pasteWithTransform(let id): pasteWithTransform(rowID: rowID, transform: id)
        case .openURL: openLinkRow(id: rowID)
        case .neverCaptureFromApp: neverCaptureFrom(rowID: rowID)
        case .showDetails: showDetails(rowID: rowID)
        case .moveToSecure: moveToSecure(rowID: rowID)
        case .delete: delete(rowID: rowID)
        }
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
        idleLockHandle = nil          // the panel is in use; idle starts at the next hide
        // fix-11 review finding 1: the other reopen entry point (see requestOpen) -- cleared
        // BEFORE the reload below, so the reload's re-derive (finding 4) is never blocked by a
        // stale "hidden" flag on a panel that is, in fact, back open.
        isPanelHidden = false
        guard !isLocked else { return }   // nothing decrypts until auth (ux #9)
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
    ///
    /// fix-11 review finding 1: also refuses while `isPanelHidden` -- a hidden panel has nothing
    /// to show a detail TO, and `selectedID`'s didSet (which calls this) can still fire after
    /// hide via the debounced-search cascade (see `loadDetail`'s guard). Falls through to
    /// `clearDetail()`, exactly the "nothing to show" branch below, so a hidden panel always
    /// ends up with no detail rather than a stale one.
    private func refreshDetailForSelection() {
        guard !isPanelHidden, settings.previewPaneEnabled, let id = selectedID else {
            clearDetail()
            return
        }
        loadDetail(for: id)
    }

    /// fix-11 review finding 1: refuses while `isPanelHidden` -- the SECOND decrypt entry point
    /// (`showDetails`/`togglePeek`/`reloadClearedOpenDetail` all funnel here too), so the guard
    /// holds even for a caller that reaches this directly rather than through
    /// `refreshDetailForSelection`. A real reopen clears the flag before `reload()` runs
    /// (`requestOpen`/`onAppear`), so this never blocks the legitimate re-derive (finding 4).
    func loadDetail(for id: UUID) {
        guard !isPanelHidden else { return }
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

    /// The decoded thumbnail for an image row, or nil. Cached after the first load. Gated
    /// the same way the previews are: a secret-shaped row, a non-image row, or recording-mask
    /// mode returns nil and never decrypts; `query.imagePayload` re-checks the expiry + mask
    /// gates in Core. The decoded bytes are held in memory only.
    public func thumbnail(for row: HistoryRow) async -> NSImage? {
        // The live recording mask is checked BEFORE the cache: a thumbnail decoded while
        // recording was off must never be served back once the mask engages. (The type/secret
        // gates are immutable per row, but re-checking them here is cheap and keeps the method
        // safe for any caller, not just the row view that already gates at the display layer.)
        guard !isMaskedForRecording, row.primaryType == .image, !isSecretShaped(row) else { return nil }
        if let cached = imageThumbnailCache.object(forKey: row.id as NSUUID) { return cached }
        guard let data = try? await query.imagePayload(for: row.id, now: now()),
              let thumbData = await Self.makeThumbnailData(from: data, maxPixel: 192),
              let thumb = NSImage(data: thumbData) else { return nil }
        imageThumbnailCache.setObject(thumb, forKey: row.id as NSUUID)
        return thumb
    }

    /// Test seam: the decoded thumbnail currently cached for `id`, or nil. Internal (not public)
    /// so the eviction tests can prove a secured image's decoded bytes are dropped from the cache,
    /// without exposing the cache to app callers (they go through the gated `thumbnail(for:)`).
    func cachedThumbnail(for id: UUID) -> NSImage? {
        imageThumbnailCache.object(forKey: id as NSUUID)
    }

    /// Decode and downscale to a thumbnail OFF the main actor (a nonisolated async function runs
    /// on the global executor, not the caller's). ImageIO decodes straight to the target size, so
    /// a large screenshot never fully decodes and never touches the main thread - scrolling can't
    /// hitch on it. Returns small PNG bytes: `Data` is Sendable, so the result crosses back to the
    /// main actor with no non-Sendable `NSImage` race, and the caller rebuilds a cheap image from
    /// them. nil on any decode failure, matching the degrade-not-crash contract of the preview path.
    nonisolated private static func makeThumbnailData(from data: Data, maxPixel: Int) async -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
            kCGImageSourceCreateThumbnailWithTransform: true,
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, PasteboardUTI.png as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, cgImage, nil)
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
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
        guard let mapped = filter.primaryType else { return searchMatchedRows.count }
        return searchMatchedRows.filter { $0.primaryType == mapped }.count
    }

    public var totalBytesPretty: String {
        let total = rows.reduce(0) { $0 + $1.byteSize }
        return ByteSizeFormat.total.string(fromByteCount: Int64(total))
    }

    /// feature-17: resolves a row by id for the mask helpers below (`ItemDetail` itself carries no
    /// `char_count`/fragment columns). Checks `rows` first (the common case), falling back to
    /// `allRows` for a row hidden by the active filter/search but still the open detail.
    private func row(for id: UUID) -> HistoryRow? {
        rows.first(where: { $0.id == id }) ?? allRows.first(where: { $0.id == id })
    }

    /// The currently open detail's real character count, or nil when nothing is open, the row
    /// carries no count, or the length signal itself must not leak (fix-25/F1). Gated exactly
    /// like `rowMaskFragments` below: a live recording already collapses the bullet count to the
    /// constant `hiddenCount`, and a locked panel shows no rows at all, so this must not still
    /// hand the "N characters" caption a real count in either state -- that would leak the exact
    /// length even though the blocks look identical. Both `secretCharCountLine` call sites
    /// (DetailPaneView's pane-on and peek renders) read ONLY this accessor, never a raw row
    /// lookup, so gating here closes both at once.
    public var detailRealCount: Int? {
        guard !isLocked, !isMaskedForRecording else { return nil }
        return detail.flatMap { row(for: $0.id)?.charCount }
    }

    /// feature-17 R6.2: wraps `SecretMaskPolicy.renderFragments` with a row's OWN stored
    /// `maskHead`/`maskTail`/`charCount` columns and the active style. Returns nil while locked
    /// or recording-masked (defense in depth: the shim's recording branch ignores fragments
    /// anyway, and a locked panel holds no rows to begin with, but this stays correct even if a
    /// stale `HistoryRow` value is passed from elsewhere). Fragments are now ordinary row
    /// metadata -- no decrypt, no cache, no wipe list entry needed: `rows`/`allRows` already
    /// carry (and already get wiped along with) these columns.
    func rowMaskFragments(_ row: HistoryRow) -> MaskFragments? {
        guard !isLocked, !isMaskedForRecording else { return nil }
        return SecretMaskPolicy.renderFragments(
            style: settings.secretMaskStyle, head: row.maskHead, tail: row.maskTail, charCount: row.charCount
        )
    }

    /// The currently open detail's fragments, resolved through the same `row(for:)` lookup as
    /// `detailRealCount` so a filtered-out-but-still-open detail still renders its fragments.
    public var detailMaskFragments: MaskFragments? {
        detail.flatMap { row(for: $0.id) }.flatMap { rowMaskFragments($0) }
    }

    public func reload() async {
        // Locked implies wiped: a capture tick (refreshPanelIfNeeded) calls this directly
        // on every change, so guard here, not just at onAppear, or it repopulates decrypted
        // previews behind the lock screen.
        guard !isLocked else { return }
        do {
            allRows = try await query.recent(limit: 500, now: now())
            revealedContent = revealedContent.filter { entry in
                allRows.contains { $0.id == entry.key }   // a departed (expired/deleted) row leaves no orphaned plaintext
            }
            refilter()
        } catch {
            allRows = []
            rows = []
        }
        reloadClearedOpenDetail()
        scheduleExpiryReload()
    }

    /// Re-derive the detail for the currently open surface (the pane's selection, or an open peek)
    /// when a reload left it cleared. `moveToSecure` drops the shown row's plaintext detail at once;
    /// once the store write has landed and reload ran, this loads the now-masked `ItemDetail` so the
    /// surface shows blocks rather than staying blank. Guarded on `detailTask == nil` so a normal
    /// reload (detail already loaded, or a load already in flight from the `selectedID` didSet) never
    /// re-decrypts.
    private func reloadClearedOpenDetail() {
        guard detail == nil, detailTask == nil else { return }
        if settings.previewPaneEnabled, let id = selectedID {
            loadDetail(for: id)
        } else if let id = peekedID {
            loadDetail(for: id)
        }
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

    /// The app calls this when the panel window hides. Cancels the pending expiry reload (no
    /// timer survives a hidden panel) and the pending unlock, then wipes the full transient
    /// content tier via `wipeTransientContent()` (fix-11 D4). That now also cancels `detailTask`
    /// and `searchTask`, so a hide mid-load or mid-search can no longer let a late result land
    /// plaintext (or a typed needle) into a hidden panel.
    ///
    /// Deliberately KEEPS `rows`/`allRows`/`searchMatchedRows`, `selectedID`, and
    /// `lastTransformID` (fix-11 D5): the row arrays hold only mask-gated preview strings, the
    /// same exposure class the popover model carries, and clearing them on every hide (hide
    /// fires on every paste) would blank the list on every reopen for no secret gained.
    /// `selectedID` is metadata; the pane re-derives its detail on reopen through the gated
    /// `loadDetail`. Lock is the structural wipe for those; the idle auto-lock armed below is
    /// the backstop that converts "hidden and idle" into "locked and wiped". Idempotent.
    ///
    /// fix-11 review finding 1: sets `isPanelHidden` FIRST, before the wipe -- `wipeTransientContent`
    /// clears `searchText`, which re-arms the debounced `$searchText` Combine sink. When that sink
    /// fires later (the panel now hidden), the guard on `loadDetail`/`refreshDetailForSelection`
    /// must already be up, or the nil-selection fallback in `apply` could decrypt a fresh detail
    /// into this now-hidden VM.
    public func panelDidHide() {
        isPanelHidden = true
        expiryReloadHandle = nil
        unlockTask?.cancel()          // ⎋ during the auth sheet: drop the pending unlock
        wipeTransientContent()
        let idle = TimeInterval(settings.idleLockSeconds)
        idleLockHandle = (idle > 0 && !isLocked)
            ? scheduleReload(now().addingTimeInterval(idle)) { [weak self] in self?.onIdleLock() }
            : nil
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

    /// Internal (not private) as the test seam that bypasses the 120 ms debounce;
    /// production callers (the Combine sink and `reload()`) still funnel through it.
    /// The empty needle applies synchronously (the common case, and the path the
    /// pill-on-empty-search test asserts immediately); a non-empty needle with a
    /// wired index runs the trigram query in a cancellable `searchTask`.
    func refilter(searchText: String, filter: CategoryFilter) {
        searchTask?.cancel()
        let needle = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !needle.isEmpty else {
            apply(matched: allRows, filter: filter)   // synchronous, exactly today
            return
        }
        guard let searchIndex else {
            // No index wired (tests, or a future caller): today's behavior, synchronous.
            apply(matched: allRows.filter { Self.rowMatches($0, needle: needle, contentIDs: nil) },
                  filter: filter)
            return
        }
        searchTask = Task { [weak self] in
            // nil = unavailable or unqualified needle -> the fallback predicate below.
            let ids = await searchIndex.matchingIDs(for: needle)
            guard let self, !Task.isCancelled else { return }
            self.apply(matched: self.allRows.filter { Self.rowMatches($0, needle: needle, contentIDs: ids) },
                       filter: filter)
        }
    }

    /// THE search predicate, pure and unit-tested. Content half: the FTS id set when
    /// the index answered (it can only narrow allRows, never add to it: a row absent
    /// from the gated recent(now:) result is not here to be matched); otherwise
    /// today's preview substring. Metadata half (the union): the source-app name,
    /// exactly the scope the rendered list already shows for every row, masked rows
    /// included. `needle` is pre-trimmed and lowercased.
    static func rowMatches(_ row: HistoryRow, needle: String, contentIDs: Set<UUID>?) -> Bool {
        if let contentIDs {
            if contentIDs.contains(row.id) { return true }
        } else if row.preview.lowercased().contains(needle) {
            return true
        }
        return row.sourceAppName?.lowercased().contains(needle) ?? false
    }

    /// The single place `rows`, the matched superset, and the selection fallback are
    /// written, for both the sync and async paths (so they cannot drift).
    private func apply(matched: [HistoryRow], filter: CategoryFilter) {
        searchMatchedRows = matched
        var working = matched
        if let type = filter.primaryType {
            working = working.filter { $0.primaryType == type }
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

/// feature-17: the mask-length constant shared by `maskedDisplay`, `detailDisplay`, and
/// `secretMaskSpec` so no surface can drift from another. `hiddenCount` is the neutral default
/// (replaces the old `8`/`12` literals). The old `maxTotalCount` glyph cap is gone (R6.4): the
/// real-size total is bounded by `HistoryQuery.previewCharBudget` instead, the same 140-char
/// budget every text preview is already capped at, with native truncation (never an appended
/// "…") doing the rest.
public enum SecretMaskDefaults {
    public static let hiddenCount = 16
}

/// feature-17 Decision 4: a masked row's render payload -- a bullet count plus optional
/// head/tail plaintext fragments (partial-identification styles). `head`/`tail` are nil for
/// `.hideAll` or when `SecretMaskPolicy`'s short-secret guard refused to show a fragment.
public struct MaskSpec: Equatable, Sendable {
    public var bulletCount: Int
    public var head: String?
    public var tail: String?

    public init(bulletCount: Int, head: String? = nil, tail: String? = nil) {
        self.bulletCount = bulletCount
        self.head = head
        self.tail = tail
    }
}

/// feature-17: combines a secret's real character count (the `char_count` column; fragments
/// carry no count of their own since the 2026-07-05 revision) and any guarded head/tail
/// fragments into the final bullet count. Real-size OFF always renders exactly
/// `SecretMaskDefaults.hiddenCount` total, fragments included; real-size ON renders
/// `min(charCount, HistoryQuery.previewCharBudget)` total -- the SAME 140-char budget every text
/// preview is capped at, not a separate constant (R6.4). A nil-or-non-positive count (real-size
/// on, no usable count) falls back to the default. Pure -> unit-tested without a decrypt.
public func secretMaskSpec(realSize: Bool, charCount: Int?, fragments: MaskFragments?) -> MaskSpec {
    let head = fragments?.head
    let tail = fragments?.tail
    let visible = (head?.count ?? 0) + (tail?.count ?? 0)
    let hiddenCount = SecretMaskDefaults.hiddenCount

    guard realSize else {
        return MaskSpec(bulletCount: max(0, hiddenCount - visible), head: head, tail: tail)
    }
    let realCount = charCount ?? 0
    guard realCount > 0 else {
        return MaskSpec(bulletCount: hiddenCount)
    }
    let total = min(realCount, HistoryQuery.previewCharBudget)
    return MaskSpec(bulletCount: max(0, total - visible), head: head, tail: tail)
}

/// feature-17 R6.7: the detail pane's "N characters" line, rendered only when the user opted
/// into real-size disclosure AND the row carries a usable count -- it compensates for the
/// glyph run being truncated at `HistoryQuery.previewCharBudget` on a long secret. Pure, next to
/// `secretMaskSpec`; nil hides the line entirely (the conservative default: off).
public func secretCharCountLine(charCount: Int?, realSize: Bool) -> String? {
    guard realSize, let charCount else { return nil }
    return "\(charCount) character\(charCount == 1 ? "" : "s")"
}

/// The on-screen text for a row's preview after the one mask gate runs. `.masked` carries a
/// `MaskSpec` (bullet count + optional head/tail fragments) so a caller can render
/// `MaskedBlocks`; `.text` is the (already length-capped) preview or "(empty)". Lets
/// `maskedDisplay` be unit-tested.
public enum RowDisplayText: Equatable {
    case masked(MaskSpec)
    case text(String)
    /// Source-compat factory for the pre-feature-17 shape (a bullet count, no fragments): keeps
    /// `.masked(count: 8)`-style call sites and test expectations compiling unchanged.
    public static func masked(count: Int) -> RowDisplayText {
        .masked(MaskSpec(bulletCount: count))
    }
    /// An unmasked image clip: render the image, not text. Carries no bytes (the detail
    /// pane reads them from `ItemDetail.body`, the row loads a thumbnail asynchronously),
    /// so the marker stays cheap to compare and the mask decision stays the one gate.
    case image
}

/// The single mask gate shared by the list row and the strip cell, so neither can
/// leak a masked secret with its own divergent `if`. A credential (whose preview is
/// empty because feature-01 never decrypts it), a redacted row, or recording-masked
/// mode yields `.masked`; otherwise the preview text. Pure → unit-testable.
/// `revealedText` is the ONE sanctioned mask bypass (feature-05). Callers pass it
/// only from HistoryPanelViewModel.revealedContent, which is populated exclusively
/// after the auth gate; the shim itself never decrypts. Precedence: the recording
/// mask beats the reveal beats the credential mask, so a revealed secret still hides
/// from a live recording. `realSize`/`fragments` (feature-17) feed ONLY the credential/
/// redacted branch: the recording branch never consumes them (R6.6), rendering the
/// CONSTANT `hiddenCount` for every row -- zero on-air length signal, harmonized with
/// `detailDisplay`'s recording branch.
public func maskedDisplay(
    for row: HistoryRow,
    isMasked: Bool,
    revealedText: String? = nil,
    realSize: Bool = false,
    fragments: MaskFragments? = nil
) -> RowDisplayText {
    if isMasked {
        return .masked(count: SecretMaskDefaults.hiddenCount)
    }
    if let revealedText {
        return .text(revealedText)
    }
    if row.redacted || row.primaryType == .credential {
        return .masked(secretMaskSpec(realSize: realSize, charCount: row.charCount, fragments: fragments))
    }
    // An unmasked image row shows a thumbnail instead of "(empty)". Reached only after the
    // recording/reveal/credential branches above, so a secret image never lands here.
    if row.primaryType == .image {
        return .image
    }
    return .text(row.preview.isEmpty ? "(empty)" : row.preview)
}

/// The display name for an image clip: its stored filename (a watched-folder screenshot's real
/// name, or the synthesized "Image.png" set at capture), falling back to "Image" for an older
/// row captured before the name column. Plaintext metadata, never clipboard content.
public func imageDisplayName(for row: HistoryRow) -> String {
    if let name = row.fileName, !name.isEmpty { return name }
    return "Image"
}

/// Whether a row is the masked SHAPE that grows the reveal eye and triggers the
/// credential paste/reveal gate, derived from the one mask gate (never a second
/// predicate). `isMasked: false` asks the type/redaction shape only, so a live
/// recording mask doesn't mark every row secret. The reveal eye, the paste gate, and
/// the reveal gate all read THIS, so they cannot drift on what counts as a secret.
public func isSecretShaped(_ row: HistoryRow) -> Bool {
    if case .masked = maskedDisplay(for: row, isMasked: false) { return true }
    return false
}

/// The detail counterpart of `maskedDisplay`: one routing for the pane and the peek,
/// so neither can leak with its own `if`. A masked body (the Core gate fired before
/// decrypt, so there is no content here at all) or recording-masked mode renders blocks.
/// Recording renders the CONSTANT default length (no length signal); the masked-body
/// branch (feature-17) routes real-size/fragments through the same `secretMaskSpec` the row
/// shim uses. `revealedText` is the same sanctioned bypass as the row shim, with the same
/// precedence: recording mask beats reveal beats the credential mask. `realCount` is the
/// selected row's `charCount` (ItemDetail itself carries no count).
public func detailDisplay(
    for detail: ItemDetail,
    isMasked: Bool,
    revealedText: String? = nil,
    realSize: Bool = false,
    fragments: MaskFragments? = nil,
    realCount: Int? = nil
) -> RowDisplayText {
    if isMasked { return .masked(count: SecretMaskDefaults.hiddenCount) }
    if let revealedText { return .text(revealedText) }
    switch detail.body {
    case .masked: return .masked(secretMaskSpec(realSize: realSize, charCount: realCount, fragments: fragments))
    case .image: return .image
    case .text(let text): return .text(text.isEmpty ? "(empty)" : text)
    }
}

/// In-preview match highlighting (feature-03 v1). Bolds and tints each
/// case-insensitive occurrence of each whitespace-separated search term inside a
/// preview string. Callers pass text from maskedDisplay's .text branch ONLY; the
/// .masked branch never reaches here, so highlighting cannot leak a secret or its
/// length. Case-insensitive but diacritic-SENSITIVE, matching what the trigram
/// index folds, so the highlight never claims a match the index would not make.
public func highlightedPreview(_ text: String, needle: String) -> AttributedString {
    var attributed = AttributedString(text)
    for term in needle.split(whereSeparator: \.isWhitespace).map(String.init) {
        var searchRange = text.startIndex..<text.endIndex
        while let found = text.range(of: term, options: .caseInsensitive, range: searchRange) {
            if let attrRange = Range(found, in: attributed) {
                attributed[attrRange].inlinePresentationIntent = .stronglyEmphasized
                attributed[attrRange].foregroundColor = .accentColor
            }
            searchRange = found.upperBound..<text.endIndex
        }
    }
    return attributed
}

public enum CategoryFilter: String, CaseIterable, Identifiable {
    case all, text, link, image, code, credential, personalInfo
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .all: return "All"
        case .text: return "Text"
        case .link: return "Links"
        case .image: return "Images"
        case .code: return "Code"
        case .credential: return "Secrets"
        case .personalInfo: return "Personal"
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
        case .personalInfo: return .personalInfo
        }
    }
}
#endif
