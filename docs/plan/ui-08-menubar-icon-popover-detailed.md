# UI 08 · Menu-bar icon states + rich popover: detailed implementation plan

**Track:** UI  **Order:** 15  **Status:** Done* (2026-06-13; user live pass pending)  **Depends on:** feature-05 (`isLocked` on the VM, `lockNow`, the gated paste/copy funnel `deliverGated`, the panic hotkey), infra-02/ui-07 (the gated paste path + `PasteCoordinator.copyToClipboard` + ConcealedType marker), ui-06 (`PanelWindow` + `ScreenCapturePolicy` screen-capture exclusion the popover reuses), fix-01 (the capture-observability seam in the poll loop where the post-capture count feed hooks)
**Companion to:** `docs/plan/ui-08-menubar-icon-popover.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (bb0f405). It names the exact files, the
pure icon-state model, the popover surface and its screen-capture protection, the masked
last-clip read that reuses the existing gate, the one-tap Paste seam that routes through the
shipped gated funnel, the count-feed wiring that fixes the stale header, and the click-model
switch from `statusItem.menu` to `statusItem.button.action`. One sentence frames the design:
**a pure `MenuBarIconState` enum maps to a layered SF Symbol image (the one testable seam),
the status item's button click opens an `NSPopover` whose hosting window is screen-capture
excluded exactly like the panel, and that popover renders the last clip through the existing
mask gate with a one-tap Paste that funnels through the same `deliverGated` chokepoint as the
panel** , so the menu bar gains glanceable state and a richer surface without opening a single
new decrypt path or a single raw pasteboard write.

## Overview

What exists at HEAD that this plan builds on:

- `MenuBarController` owns one `NSStatusItem`, sets `statusItem.menu = menu` (so the menu's
  actions fire DURING menu tracking, the fix-01/ui-06 observation), and rebuilds a plain
  `NSMenu` on every `updateState`. The button image is a static `doc.on.clipboard` template.
  `updateState(itemCount:paused:syncStatus:)` exists and stores all three, but the icon never
  changes and the count is wrong (see below). `ClosureMenuItem` lives in this file and is
  SHARED with ui-07's `RowMenuPresenter` (`Sources/CopyNestUI/Panel/RowMenuPresenter.swift:106`):
  it must not be removed or renamed.
- **The stale-count gap (this plan's cross-cutting fix).** `MenuBarController.updateState` is
  called exactly once, from `AppDelegate.togglePause`, always with `itemCount: 0`. Nothing
  feeds the real history count on launch or after a capture, so the header reads
  "CopyNest · 0 items" against a populated DB (PROGRESS "Discovered cross-cutting gaps" →
  "Menu-bar header count is stale", flagged "natural fix lands with ui-08"). THIS PLAN FIXES IT.
- `AppDelegate` already holds every wire this plan needs: `panelVM` (with `isLocked`,
  `cloudStatusText`, `deliverGated`, `copyRow`, `availableTransforms`), `historyQuery`
  (`recent(now:)`, `pasteRequest`, `fullPreview`), `pasteCoordinator` (`copyToClipboard`),
  `copy(rowID:)` / `setTTL` / `paste` / `lockNow` / `togglePause` / `openSettings` /
  `showOrToggleStrip` / `showAbout`, the `recordingDetector.$isRecording` sink, and the
  per-capture refresh in `startPolling`'s poll callback (`refreshPanelIfNeeded()`), which is
  exactly where the count feed hooks.
- `HistoryQuery.recent(limit:now:)` already gates on `notExpiredCondition`, so the count of
  visible items is `recent(...).count` (no separate decrypt; the panel already runs this read
  on every open). There is NO `count()` query today, and this plan adds a thin metadata-only
  one rather than decrypting 500 previews just to count.
- The mask family is fixed and must not fork: `maskedDisplay(for:isMasked:)` /
  `isSecretShaped(_:)` (UI, `HistoryPanelViewModel.swift`) and `shouldMaskPreview` (Core).
  The last-clip preview renders through `maskedDisplay`, never a new `if` and never a new read.
- `PanelWindow` sets `sharingType = ScreenCapturePolicy.allowsCaptureOfProtectedWindows ?
  .readOnly : .none` (release is hard-wired `.none`; the debug opt-in is the only flip,
  `#if DEBUG`-gated inside `ScreenCapturePolicy`). The popover, which shows clipboard content,
  must route its window's `sharingType` through the SAME `ScreenCapturePolicy`, never hard-code.
- `feature-05` deferred the locked menu-bar ICON to here explicitly (its Non-goals: "The
  menu-bar 'Locked' icon state (ux #1): ui-08 owns the icon-state rework; noted there").
- `cloudStatusText` is `"Synced"` on the VM, a stub: `CloudSyncService` is a no-op and
  feature-12 (CloudKit sync) is blocked on provisioning. The iCloud line is cosmetic.
- ui-10 (Update notes) is `todo` and `lastSeenVersion` does not exist anywhere, so "What's New"
  and the update icon badge have no real trigger yet.

The binding rules this plan inherits:

- **feature-05:** a secret-shaped last clip must mask in the preview and demand Touch ID on a
  one-tap Paste; `isSecretShaped` is the one secret-shape predicate; `deliverGated` is the one
  content-delivery chokepoint; locked is a real state the icon must reflect.
- **infra-02/ui-07:** any path that re-places a secret on the pasteboard stamps ConcealedType,
  sets `org.nspasteboard.source`, and reports its changeCount to the poller skip. Copy/paste of
  a credential is gated. No raw `NSPasteboard` write.
- **ui-06:** the screen-capture exclusion goes through `ScreenCapturePolicy`; new
  capture-protected windows never hard-code `.none`.
- **fix-01:** the menu-tracking run loop fired actions DURING tracking (the reason ⌥⌘V from the
  status menu was flaky). A popover opened from `statusItem.button.action` sidesteps that whole
  class: the click handler returns, then the popover shows.
- **fix-03:** determinism via injected seams and awaitable internal task handles; zero sleeps in
  tests. The capturing pulse is the one new timed effect; its STATE is pure/testable, the
  animation is the impure edge (review-verified).
- **ui-07's hidden-not-disabled precedent:** an entry whose backing feature does not exist yet
  is HIDDEN, not shown disabled (macOS reserves disabled for "not applicable right now"). What's
  New (ui-10 absent) follows this.

### The seven decisions, locked

1. **Popover surface: `NSPopover` hosting a SwiftUI view, with its detachment/backing window
   screen-capture-excluded through `ScreenCapturePolicy` (SECURITY, the central call).** The
   popover shows the LAST CLIP's content, which is clipboard content on a new on-screen surface,
   so it must get the SAME exclusion as the panel: not visible to screen recording in release,
   debug-opt-in only via the existing `ScreenCapturePolicy`. `NSPopover` itself has no
   `sharingType`; the protection lives on the WINDOW that backs it. The mechanism: keep a
   reference to the popover, and after `show(relativeTo:...)` set the sharing type on the
   popover's hosting window via `MenuBarController` reading `ScreenCapturePolicy`
   (`popover.contentViewController?.view.window?.sharingType = ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none`).
   `NSPopover`'s content window is created lazily when shown, so the set happens in a
   `popoverDidShow`-equivalent (the `NSPopoverDelegate` callback, where the window exists). An
   `NSPopover` is chosen over a borderless `NSWindow` because it gives the anchored-arrow chrome
   and click-outside dismissal for free, and the one thing it lacks (a `sharingType` knob) is a
   one-line set on its backing window. Considered and rejected: a hand-rolled borderless
   hosting `NSWindow` (we would re-implement anchoring + auto-dismiss + the arrow, for the sole
   gain of setting `sharingType` at construction, which the delegate hook already covers). The
   protection is verified by review (the delegate sets it from `ScreenCapturePolicy`, never a
   literal `.none`/`.readOnly`) plus a pure test that `ScreenCapturePolicy.resolve(...)` answers
   `false` in the release shape, the same guard `PanelWindow` relies on.
2. **Last-clip preview reuses the mask gate; no new read, no new decrypt surface (SECURITY).**
   The popover does NOT decrypt anything itself. It is handed a small, already-gated value
   object built by `AppDelegate` from the data the VM/query already produce: the most-recent
   `HistoryRow` (from `query.recent(limit: 1, now:)`, the SAME gated read the panel uses, whose
   `preview` is already empty for a secret) plus the recording-mask flag. The popover renders
   the preview through the EXISTING `maskedDisplay(for:isMasked:)` shim: a credential/redacted
   last clip shows `▓` blocks (or a lock glyph + "Hidden"), never plaintext, exactly like a row;
   a live recording masks it too (the `isMaskedForRecording` flag flows in). If the row is
   empty/absent (fresh launch, empty history), the last-clip block is hidden and only the quick
   row + command list show. This keeps the popover's content path identical to the panel's row
   path: one gate, no fork.
3. **One-tap Paste routes through the EXISTING gated funnel; the popover reuses the panel VM's
   paste seam, it does not host a second VM (SECURITY).** "Paste" on the last clip calls a thin
   `AppDelegate.pasteLastClip()` that resolves the most-recent row id and routes it through the
   SAME `paste(rowID:asPlainText:)` the panel uses, which goes through `deliverGated` →
   `onPaste` → `PasteCoordinator.paste` (ConcealedType stamped for secrets, source marker,
   poller skip). A credential last clip therefore demands Touch ID just like in the panel, fails
   closed on a nil gate, and a row revealed this session in the panel pastes without a second
   prompt (the `revealedContent` grant lives on the panel VM, which is the one the popover's
   paste also drives). Decision: clicking Paste CLOSES the popover (genre-standard: the action
   is done, focus returns to the target app, mirroring the panel's hide-on-paste). The popover
   does not own paste logic; it sends an action up to `MenuBarController`'s `onAction`, which the
   `AppDelegate` switch routes to `pasteLastClip()`. Rejected: giving the popover its own
   `HistoryPanelViewModel` instance (a second VM would have its own `revealedContent`,
   `isLocked`, settings, and could drift from the panel; the panel VM is the single source of
   truth for paste state, so the popover reuses it through the app, not a clone).
4. **Icon states: a pure `MenuBarIconState` enum with a documented precedence, mapped to a
   layered SF Symbol image by a pure function; the pulse is a brief state flip reverting via a
   cancellable task.** States: `idle`, `capturing` (~150 ms pulse on a real capture commit),
   `locked` (lock badge), `syncBusy` (rotating arrow, stub), `updateAvailable` (sparkle badge,
   stub until ui-10). Precedence, from highest: **locked > capturing > syncBusy > updateAvailable
   > idle** (locked beats everything: if the app is locked the user must see the lock, even
   mid-capture or mid-sync; capturing beats the two stub states because it is the only real
   transient signal today). The mapping `MenuBarIconState.symbol` → `(baseSymbolName,
   badge: BadgeSpec?)` is a PURE function, unit-tested as a table; the actual
   `NSImage(systemSymbolName:)` composition + `statusItem.button.image` assignment is the impure
   edge, review-verified. The capturing pulse: `pulseCapture()` flips a stored
   `isCapturePulsing` bool true, recomputes the icon, and schedules a revert via an injected
   `ButtonPulseScheduler` seam (the same fix-03/feature-05 injected-scheduler style:
   `@MainActor (TimeInterval, @escaping @MainActor () -> Void) -> AnyCancellable`, production
   wraps a sleeping `Task`, tests inject a spy that fires on command). The revert clears the
   bool and recomputes. So "what state is the icon in" is a pure function of
   `(paused, isLocked-driven lockBadge, isCapturePulsing, syncBusy, updateAvailable)` and is
   fully testable; only the symbol-image build and the timer wrapper are not. (Pause does NOT
   get its own icon overlay in v1; the ux #1 icon mock shows only capturing/locked/sync/update.
   Paused state shows in the quick row's Pause/Resume label and is fed to the controller as
   today.)
5. **The stale-count fix: a thin metadata-only `HistoryQuery.count(now:)`, fed to the controller
   on launch and after every capture; refresh-on-capture + on-popover-open, not a live
   subscription.** A new `HistoryQuery.count(now: Date) async throws -> Int` runs
   `SELECT COUNT(*) FROM items WHERE \(notExpiredCondition)` (the SAME visibility predicate
   `recent` uses, so the header counts exactly the rows the panel would show, expired-unpinned
   excluded). It is metadata-only: no payload read, no decrypt. `AppDelegate` calls it (1) at the
   end of `bootstrap()` to seed the launch count, (2) in the `startPolling` poll callback right
   after `refreshPanelIfNeeded()` (the capture cadence fix-01 already runs there), and (3) when
   the popover is about to open (cheap, keeps it fresh if a capture happened while the menu was
   idle). A new `AppDelegate.refreshMenuBarCount()` does the read and calls
   `menuBar?.updateState(...)`. Rejected: a live Combine subscription on the store (no such
   publisher exists; capture lands through the actor `ClipStore`, and the poll callback is
   already the one place the app learns a capture happened, so piggybacking on it is the minimal,
   correct hook). `togglePause`'s existing `updateState(itemCount: 0, ...)` is corrected to pass
   the real count too (it currently zeroes the header on every pause).
6. **Popover content + actions: last clip (mask-aware) + one-tap Paste; quick row
   (Pause · Lock · Settings); count header; Open history; iCloud status line (stub); About;
   Quit. What's New is HIDDEN until ui-10; sync-busy + sparkle are stubs.** Wired:
   Paste-last-clip (decision 3), Pause (`togglePause`), Lock (`lockNow`, the same path the menu
   item used), Settings (`openSettings`), Open history (`showOrToggleStrip`, the ⌥⌘V path),
   About (`showAbout`), Quit (`NSApp.terminate`). The count header is the fixed count from
   decision 5. The iCloud line renders `cloudStatusText` ("Synced") + a stub "last sync" line,
   cosmetic (feature-12 not built), labelled in the doc sync as a placeholder. What's New is
   HIDDEN (not disabled) because ui-10 and `lastSeenVersion` do not exist; the entry and the
   sparkle icon badge land with ui-10 (the ui-07 hidden-not-disabled precedent). Lock, Pause,
   Settings appear ONLY in the quick row, never repeated below (done-criterion step 3).
7. **The click model: `statusItem.button.action` opens the popover on left-click; right-click
   keeps a minimal fallback `NSMenu` (Open history · Settings · Quit).** The status item moves
   off `statusItem.menu = menu` (which fired actions during tracking, fix-01) to
   `statusItem.button.action = #selector(...)` + `sendAction(on: [.leftMouseUp, .rightMouseUp])`.
   Left-click toggles the popover (show if hidden, close if shown, the standard menu-bar-popover
   behavior). Right-click pops a tiny `NSMenu` with the few "I just want out" commands
   (Open history, Settings, Quit) so power users and edge cases (popover failing to show under
   some space configs) keep an escape hatch; it is built with the SHARED `ClosureMenuItem` (so
   that type stays used and un-renamed, keeping ui-07's `RowMenuPresenter` compiling). The
   popover reflects LIVE pause and lock state every time it opens (it is rebuilt/refreshed on
   open from the current `paused` + `isLocked`), so the quick row's Pause/Resume label and any
   lock affordance are never stale. Setting `statusItem.button.action` does NOT remove
   `ClosureMenuItem`; only `statusItem.menu` stops being the primary surface.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/MenuBar/MenuBarIconState.swift` **(new)** | `MenuBarIconState` enum + `BadgeSpec` + the pure `resolve(paused:locked:capturing:syncBusy:updateAvailable:)` and `symbol` mapping: the unit-tested icon model |
| `Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift` **(new)** | the SwiftUI popover body (last clip via `maskedDisplay`, one-tap Paste, quick row, count header, command list); a small `MenuBarPopoverModel` value (last `HistoryRow?` + `isMaskedForRecording` + `paused` + `isLocked` + `itemCount` + `cloudStatusText`) it renders from |
| `Sources/CopyNestUI/MenuBar/MenuBarController.swift` | icon-state composition + `pulseCapture()` + the injected `ButtonPulseScheduler`; the click-model switch (`button.action`, left = popover toggle, right = fallback menu); host/show the `NSPopover`, set its window `sharingType` via `ScreenCapturePolicy` in the delegate; new `Action` cases (`pasteLastClip`); `updateState` gains the popover-model fields; KEEP `ClosureMenuItem` |
| `Sources/CopyNestCore/Storage/HistoryQuery.swift` | `count(now:)`: one `SELECT COUNT(*)` carrying `notExpiredCondition`, metadata-only |
| `Sources/CopyNestApp/AppDelegate.swift` | `refreshMenuBarCount()` (read `count` + `updateState`), call it in `bootstrap` tail, in the `startPolling` poll callback, and on popover-open; `pasteLastClip()` (resolve newest row id → `paste(rowID:)`); feed `panelVM?.isLocked` / `cloudStatusText` / the recording flag and the last row into `updateState`; the menu-bar `onAction` switch gains `.pasteLastClip`; correct `togglePause` to pass the real count |
| `docs/ui-design.md` §5.1 / §5.2 | §5.1 PLANNED → SHIPPED (partial): icon states wired (idle/capturing/locked), sync/update stubbed; §5.2 note the popover replaces the menu, count is live |
| `docs/feature-implementation.md` §9 / §2 area E | "Icon state overlays" + "Rich popover" rows → Shipped (partial: capturing/locked live, sync/update stubbed; What's New hidden until ui-10) |
| `Tests/CopyNestUITests/MenuBarIconStateTests.swift` **(new)** | the icon-state resolve + symbol matrix (precedence, pulse, stubs) |
| `Tests/CopyNestUITests/MenuBarPopoverModelTests.swift` **(new)** | the popover model's last-clip masking (credential → masked, recording → masked, empty → hidden) + quick-row state reflection, reusing the VM mask helpers |
| `Tests/CopyNestCoreTests/HistoryQueryCountTests.swift` **(new)** | `count(now:)` against the expiry gate (excludes expired-unpinned, counts pinned past TTL, metadata-only) |

Untouched on purpose: `RowMenuPresenter.swift` and `RowMenuModel.swift` (the row menu is
unrelated; `ClosureMenuItem` stays put and stays used), `HistoryPanelViewModel.swift` (the
popover reuses its paste seam THROUGH the app, adds nothing to the VM), `PanelWindow.swift` /
`ScreenCapturePolicy.swift` (the popover reads the existing policy, does not change it), the
capture/store/crypto layers (the count is metadata-only; the paste path is the shipped one).

## Implementation steps

### Step 1: `MenuBarIconState.swift` (the pure icon model)

`Sources/CopyNestUI/MenuBar/MenuBarIconState.swift`, GPL header as usual. Everything that can
be pure is pure, so the matrix unit-tests without AppKit image composition.

```swift
/// What the status-item glyph is showing. A view swap over one base symbol with at most
/// one badge overlay. Pure: resolve() picks the state from app signals and symbol maps it
/// to a base + badge, both unit-tested. The NSImage composition and the button.image
/// assignment are the impure edge in MenuBarController.
public enum MenuBarIconState: Equatable, Sendable {
    case idle
    case capturing        // ~150 ms pulse on a real capture commit
    case locked           // the app is locked (feature-05); a lock badge
    case syncBusy         // CloudKit pushing (feature-12 stub; never set in v1)
    case updateAvailable  // an update is waiting (ui-10 stub; never set in v1)

    /// Precedence when several signals are true at once, highest first:
    /// locked beats everything (the user must see the lock even mid-capture),
    /// capturing beats the two stub signals (it is the only real transient today).
    /// Pure -> the table test pins every combination.
    public static func resolve(
        paused: Bool,            // reserved: paused shows in the quick row, not the icon (v1)
        locked: Bool,
        capturing: Bool,
        syncBusy: Bool,
        updateAvailable: Bool
    ) -> MenuBarIconState {
        if locked { return .locked }
        if capturing { return .capturing }
        if syncBusy { return .syncBusy }
        if updateAvailable { return .updateAvailable }
        return .idle
    }

    /// The base SF Symbol plus an optional corner badge. The base is always the
    /// clipboard glyph; the badge is the state signal. Colors match the ux #1 mock
    /// (green pulse, gray lock, accent sync, indigo sparkle). Pure.
    public var symbol: (base: String, badge: BadgeSpec?) {
        switch self {
        case .idle:            return ("doc.on.clipboard", nil)
        case .capturing:       return ("doc.on.clipboard", BadgeSpec(symbol: "circle.fill", corner: .topTrailing, tint: .capturing))
        case .locked:          return ("doc.on.clipboard", BadgeSpec(symbol: "lock.fill", corner: .bottomTrailing, tint: .neutral))
        case .syncBusy:        return ("doc.on.clipboard", BadgeSpec(symbol: "arrow.triangle.2.circlepath", corner: .bottomTrailing, tint: .accent))
        case .updateAvailable: return ("doc.on.clipboard", BadgeSpec(symbol: "sparkle", corner: .topTrailing, tint: .update))
        }
    }
}

/// A corner badge overlaid on the base glyph. Pure data; MenuBarController composes the
/// actual layered NSImage from it.
public struct BadgeSpec: Equatable, Sendable {
    public enum Corner: Equatable, Sendable { case topTrailing, bottomTrailing }
    public enum Tint: Equatable, Sendable { case capturing, neutral, accent, update }
    public let symbol: String
    public let corner: Corner
    public let tint: Tint
}
```

Notes the implementer should not re-litigate: pause is a `resolve` parameter but maps to no
badge in v1 (the ux mock has no paused icon; paused is a quick-row label). The base symbol stays
`doc.on.clipboard` so the glyph never "jumps" between states; only the badge changes. Tints are
symbolic (not raw `NSColor`) so the pure layer stays AppKit-free and Liquid-Glass-safe; the
controller maps a `Tint` to a system color at composition time, respecting Dark Mode / Increase
Contrast (CLAUDE.md §5: don't hard-code pre-Tahoe colors).

### Step 2: `HistoryQuery.count(now:)` (the count source)

`Sources/CopyNestCore/Storage/HistoryQuery.swift`, after `isPinned`:

```swift
/// The count of VISIBLE rows for the menu-bar header. Carries notExpiredCondition (the
/// SAME visibility gate recent() uses), so the header counts exactly what the panel would
/// show: expired unpinned rows are excluded, pinned rows past TTL still count. Metadata
/// only -- COUNT over the items table, no payload read, no decrypt. Binds one argument:
/// now.timeIntervalSince1970.
public func count(now: Date = Date()) async throws -> Int {
    try await dbQueue.read { db in
        try Int.fetchOne(
            db,
            sql: "SELECT COUNT(*) FROM items WHERE \(Self.notExpiredCondition)",
            arguments: [now.timeIntervalSince1970]
        ) ?? 0
    }
}
```

This is the SEVENTH consumer of `notExpiredCondition` (recent, pasteRequest, fullPreview,
indexableEntries, attachOCRText, revealContentBypassingMask, count). It is the only one that
reads no payload at all.

### Step 3: `MenuBarPopoverContent.swift` (the SwiftUI popover body)

`Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift`. The popover renders from a small value
the controller hands in, NOT from a live VM. The last-clip preview goes through the EXISTING
`maskedDisplay` shim, so a secret masks exactly as in a row.

```swift
/// What the popover renders, assembled by AppDelegate from already-gated data: the most
/// recent visible row (its `preview` is already empty for a secret, the feature-01 gate),
/// the live recording-mask flag, and the menu-bar state. The popover decrypts NOTHING; it
/// only renders this value and sends actions up through onAction.
struct MenuBarPopoverModel: Equatable {
    var lastClip: HistoryRow?       // nil = empty history / fresh launch -> hide the last-clip block
    var isMaskedForRecording: Bool
    var paused: Bool
    var isLocked: Bool
    var itemCount: Int
    var cloudStatusText: String     // "Synced" stub today (feature-12 not built)
}

struct MenuBarPopoverContent: View {
    let model: MenuBarPopoverModel
    let onAction: (MenuBarController.Action) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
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
            // the VM's `cloudStatusText` ("Synced") + a placeholder last-sync line.
            Text("iCloud Sync: \(model.cloudStatusText)")
                .font(.system(size: 11)).foregroundStyle(.secondary)
            // NOTE: "What's New" is intentionally ABSENT (hidden, not disabled): ui-10 and
            // `lastSeenVersion` don't exist yet (the ui-07 hidden-not-disabled precedent).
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
            // ... type chip from PrimaryType.indicatorColor/iconName (reuse RowAppearance) ...
            switch maskedDisplay(for: row, isMasked: model.isMaskedForRecording) {
            case .masked(let count):
                MaskedBlocks(count: count)      // the same ▓ rendering the row uses
            case .text(let preview):
                Text(preview).lineLimit(2).font(.system(size: 12))
            }
            Spacer()
            Button("Paste") { onAction(.pasteLastClip) }
                .buttonStyle(.borderedProminent).controlSize(.small)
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
```

Notes: the popover reuses `maskedDisplay` and `RowAppearance`'s `indicatorColor`/`iconName`
(both already `internal` in `CopyNestUI`, same module). It carries NO paste/decrypt logic; every
button sends a `MenuBarController.Action` up. `MaskedBlocks` is the existing `▓` rendering
factored out of `HistoryRowView` if not already shared (a small extract; if the row's mask glyph
is inline, lift it to a tiny shared `View` so the popover and the row can't draw masks
differently). The What's New omission is a comment, not a disabled control, by the ui-07 rule.

### Step 4: `MenuBarController.swift` (icon composition, pulse, click model, popover host)

`Sources/CopyNestUI/MenuBar/MenuBarController.swift`. KEEP `ClosureMenuItem` exactly as is
(ui-07 depends on it). New seam + state:

```swift
/// Schedules one MainActor revert after a delay and returns a cancellation handle.
/// Production wraps a sleeping Task; tests inject a spy that fires on command (the fix-03/
/// feature-05 injected-scheduler style: the pulse STATE is testable, the timer is not).
public typealias ButtonPulseScheduler = @MainActor (
    _ after: TimeInterval, _ revert: @escaping @MainActor () -> Void
) -> AnyCancellable

private let pulse: ButtonPulseScheduler
private var pulseHandle: AnyCancellable?
private var isCapturePulsing = false
private var locked = false
private var syncBusy = false            // feature-12 stub; never set true in v1
private var updateAvailable = false     // ui-10 stub; never set true in v1
private let popover = NSPopover()
private var popoverModel = MenuBarPopoverModel(/* defaults */)
/// Called when the popover is about to show, so the app can refresh the count/model.
public var onPopoverWillShow: (() -> Void)?
```

Init gains `pulse:` (defaulted to a production wrapper), wires the popover, and switches the
click model:

```swift
public init(
    pulse: @escaping ButtonPulseScheduler = MenuBarController.systemPulseScheduler,
    onAction: @escaping @MainActor (Action) -> Void
) {
    self.pulse = pulse
    self.onAction = onAction
    self.statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
    super.init()
    configureButton()
    configurePopover()
    applyIcon()                 // idle at first
}

private func configureButton() {
    guard let button = statusItem.button else { return }
    button.toolTip = "CopyNest (⌥⌘V)"
    // Off statusItem.menu (which fired actions during menu tracking, fix-01/ui-06) and onto
    // a button action: left-click toggles the popover, right-click pops the fallback menu.
    button.target = self
    button.action = #selector(statusItemClicked)
    button.sendAction(on: [.leftMouseUp, .rightMouseUp])
}

private func configurePopover() {
    popover.behavior = .transient           // click-outside dismisses, like a menu
    popover.delegate = self                 // for the sharingType set on show (decision 1)
    // contentViewController set/refreshed on each open from the current model.
}

@objc private func statusItemClicked() {
    guard let event = NSApp.currentEvent else { return showPopover() }
    if event.type == .rightMouseUp { showFallbackMenu() } else { togglePopover() }
}
```

The popover show/refresh, with the SECURITY-critical sharing-type protection:

```swift
private func togglePopover() {
    if popover.isShown { popover.performClose(nil); return }
    showPopover()
}

private func showPopover() {
    onPopoverWillShow?()        // app refreshes the count + model just-in-time
    popover.contentViewController = NSHostingController(
        rootView: MenuBarPopoverContent(model: popoverModel) { [weak self] action in
            self?.popover.performClose(nil)        // a chosen action closes the popover
            self?.onAction(action)
        }
    )
    guard let button = statusItem.button else { return }
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
}

// NSPopoverDelegate: the content window exists once shown, so set its sharingType HERE.
// The popover shows clipboard content, so it gets the SAME screen-capture exclusion as the
// panel, through the SAME ScreenCapturePolicy (release = .none, debug opt-in = .readOnly).
// Never hard-code .none here: the debug automation path must be able to screenshot it.
public func popoverDidShow(_ notification: Notification) {
    popover.contentViewController?.view.window?.sharingType =
        ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none
}
```

The fallback right-click menu (minimal, uses the SHARED `ClosureMenuItem`):

```swift
/// Right-click escape hatch: the few "just get me out" commands, in case the popover can't
/// surface under some Space configs. Built with the SHARED ClosureMenuItem (so that type
/// stays used and ui-07's RowMenuPresenter keeps compiling). Popped, not assigned to
/// statusItem.menu, so it never reinstates the during-tracking action firing fix-01 removed.
private func showFallbackMenu() {
    let menu = NSMenu()
    addItem(menu, title: "Open history…", keyEquivalent: "v", modifiers: [.option, .command]) { [weak self] in self?.onAction(.openHistory) }
    addItem(menu, title: "Settings…", keyEquivalent: ",") { [weak self] in self?.onAction(.openSettings) }
    menu.addItem(.separator())
    addItem(menu, title: "Quit", keyEquivalent: "q") { [weak self] in self?.onAction(.quit) }
    statusItem.button?.performClick(nil)   // or: menu.popUp(positioning:at:in:) at the button
}
```

Icon composition + pulse:

```swift
private func currentIconState() -> MenuBarIconState {
    MenuBarIconState.resolve(paused: paused, locked: locked,
                             capturing: isCapturePulsing,
                             syncBusy: syncBusy, updateAvailable: updateAvailable)
}

/// Compose the layered SF Symbol image from the pure state and assign it. The pure
/// (base, badge) comes from MenuBarIconState.symbol; this method only builds the NSImage
/// (base template + a small tinted badge in the spec'd corner) and assigns button.image.
/// Tints map to system colors at THIS point so Dark Mode / Increase Contrast are honored
/// (no hard-coded pre-Tahoe colors, CLAUDE.md §5).
private func applyIcon() {
    let (base, badge) = currentIconState().symbol
    statusItem.button?.image = Self.composeIcon(base: base, badge: badge)   // impure edge
}

/// Flip to the capturing badge briefly on a real capture, reverting via the injected
/// scheduler. State-only here (pure-testable: isCapturePulsing true then false); the
/// animation is the timer. Re-pulsing while already pulsing just resets the revert.
public func pulseCapture() {
    isCapturePulsing = true
    applyIcon()
    pulseHandle = pulse(0.15) { [weak self] in
        self?.isCapturePulsing = false
        self?.applyIcon()
    }
}
```

`updateState` grows the model fields and recomputes the icon (locked drives the lock badge):

```swift
public func updateState(
    itemCount: Int, paused: Bool, syncStatus: String,
    isLocked: Bool, lastClip: HistoryRow?, isMaskedForRecording: Bool, cloudStatusText: String
) {
    self.itemCount = itemCount
    self.paused = paused
    self.syncStatus = syncStatus
    self.locked = isLocked
    self.popoverModel = MenuBarPopoverModel(
        lastClip: lastClip, isMaskedForRecording: isMaskedForRecording,
        paused: paused, isLocked: isLocked, itemCount: itemCount, cloudStatusText: cloudStatusText
    )
    applyIcon()
}
```

(`syncBusy`/`updateAvailable` stay false in v1; their setters are the seam ui-10/feature-12 flip.
The production `systemPulseScheduler` is a sleeping `Task` wrapper, the twin of
`HistoryPanelViewModel.systemExpiryScheduler`.)

### Step 5: `AppDelegate.swift` (count feed, last-clip paste, model wiring)

Two new methods and a few wire-ups. The count feed is the cross-cutting fix.

```swift
/// Refresh the menu-bar header count + popover model from the current store/VM state. The
/// count is the metadata-only HistoryQuery.count (no decrypt); the last clip is the newest
/// VISIBLE row from the SAME gated recent() read the panel uses (its preview is already
/// empty for a secret). Fed on launch, after every capture, and on popover-open.
private func refreshMenuBarCount() {
    guard let query = historyQuery else { return }
    Task { [weak self] in
        let now = Date()
        let count = (try? await query.count(now: now)) ?? 0
        let last = (try? await query.recent(limit: 1, now: now))?.first
        guard let self else { return }
        self.menuBar?.updateState(
            itemCount: count,
            paused: self.paused,
            syncStatus: self.paused ? "Paused" : "Up to date",
            isLocked: self.panelVM?.isLocked ?? self.mustAuthenticateOnOpen,
            lastClip: last,
            isMaskedForRecording: self.recordingDetector?.isRecording ?? false,
            cloudStatusText: self.panelVM?.cloudStatusText ?? "Synced"
        )
    }
}

/// One-tap Paste of the last clip from the popover. Resolves the newest VISIBLE row and
/// routes it through the SAME gated paste path the panel uses (deliverGated -> onPaste ->
/// PasteCoordinator.paste): a credential demands Touch ID and is re-placed ConcealedType,
/// a revealed row pastes without a second prompt, nil gate fails closed. NOT a raw write.
private func pasteLastClip() {
    guard let query = historyQuery else { return }
    Task { [weak self] in
        guard let id = (try? await query.recent(limit: 1, now: Date()))?.first?.id else { return }
        self?.paste(rowID: id, asPlainText: false)
    }
}
```

Wire-ups:
- `configureMenuBar()`'s `onAction` switch gains `case .pasteLastClip: self.pasteLastClip()`,
  and sets `self.menuBar?.onPopoverWillShow = { [weak self] in self?.refreshMenuBarCount() }`.
- The capturing pulse: in `startPolling`'s poll callback, after the existing
  `await self.refreshPanelIfNeeded()`, the app learns a capture happened only if the snapshot
  was actually stored. Simplest correct hook: have `CaptureCoordinator.handle` already returns
  nothing observable, so drive the pulse + count off the poll callback firing AND the count
  changing (compute the count once, pulse if it grew). Concretely: `refreshMenuBarCount()` is
  called from the poll callback; a small `lastKnownCount` compare in `MenuBarController.updateState`
  (or in the app) fires `menuBar?.pulseCapture()` when the count increases. This keeps the pulse
  honest (it flashes on a real commit, not on a skipped/duplicate copy) without a new capture
  callback. (If a dedicated `onCommit` seam is preferred, add an optional
  `onCommit: (() -> Void)?` to `CaptureCoordinator` fired after a successful `store.insert`; the
  count-grew heuristic avoids touching Core and is the recommended v1.)
- `bootstrap()` tail: after the index build line, call `refreshMenuBarCount()` so the header is
  correct at launch (fixes "0 items" against a populated DB).
- `togglePause()`: replace `menuBar?.updateState(itemCount: 0, paused: paused, syncStatus: ...)`
  with a call to `refreshMenuBarCount()` (which passes the REAL count + paused), so pausing no
  longer zeroes the header.
- The lock path: `lockNow` and unlock already flip `panelVM?.isLocked` / `mustAuthenticateOnOpen`;
  call `refreshMenuBarCount()` at the end of `lockNow` and in the `onUnlock` closure so the lock
  badge appears/clears promptly. (The icon reads `isLocked` from the model, so feeding the model
  is enough.)

### Step 6: doc sync

- `docs/ui-design.md` §5.1: PLANNED → **SHIPPED (partial)**. Icon states wired for idle /
  capturing (~150 ms pulse) / locked; sync-busy and update badges stubbed (feature-12 / ui-10).
  §5.2: the click now opens the rich popover (last clip + one-tap Paste + quick row), the count
  header is live, the iCloud line is a cosmetic stub.
- `docs/feature-implementation.md` §9 and §2 area E: "Icon state overlays" and "Rich popover"
  rows → Shipped (partial). Note: capturing/locked live; sync/update stubbed; What's New HIDDEN
  until ui-10; the popover is screen-capture-excluded like the panel.

## Security invariants

- **The popover is screen-capture-excluded exactly like the panel.** It shows the last clip,
  which is clipboard content on a new surface; its backing window's `sharingType` is set in
  `popoverDidShow` from `ScreenCapturePolicy.allowsCaptureOfProtectedWindows` (release = `.none`,
  unconditional; the only flip is the `#if DEBUG`-gated automation opt-in, same as `PanelWindow`).
  Never a hard-coded `.none`/`.readOnly`. Verified by review (the delegate reads the policy) plus
  the pure `ScreenCapturePolicy.resolve(...)` release-shape test the panel already relies on.
- **The last clip masks credentials and never adds a decrypt surface.** The preview renders
  through the EXISTING `maskedDisplay(for:isMasked:)` shim over the newest VISIBLE `HistoryRow`,
  whose `preview` is already empty for a secret (the feature-01 gate ran in `recent`). A live
  recording masks every clip (`isMaskedForRecording` flows in). The popover decrypts NOTHING; it
  reads no payload; there is no new Core read beyond the gated `recent(limit: 1)` / `count` the
  panel and header already use.
- **One-tap Paste gates and stamps ConcealedType.** It routes through the SAME
  `paste(rowID:asPlainText:)` → `deliverGated` → `onPaste` → `PasteCoordinator.paste` the panel
  uses: a secret-shaped last clip demands Touch ID when `requireTouchIDForCredentials` is on,
  fails closed on a nil gate, re-places the credential with `org.nspasteboard.ConcealedType` +
  `org.nspasteboard.source`, and reports its changeCount to the poller skip. No raw
  `NSPasteboard` write, no second VM with its own (drift-prone) reveal/lock state.
- **The locked icon reflects real lock; the popover's Lock calls the existing `lockNow`.** The
  lock badge is driven by `isLocked` fed into the model (precedence: locked beats every other
  badge). The quick-row Lock action calls the same `lockNow` the menu item used, which wipes the
  panel VM's plaintext (feature-05). Pausing/locking can never leave a stale popover: it is
  rebuilt from the current `paused`/`isLocked` on every open.
- **The count is a metadata-only read of VISIBLE rows.** `HistoryQuery.count(now:)` is a
  `COUNT(*)` carrying `notExpiredCondition` (the seventh carrier), no payload, no decrypt; it
  counts exactly what `recent` would return (expired-unpinned excluded, pinned-past-TTL counted),
  so the header can never over-report or leak an expired secret's existence.
- **No new entitlement, no content in logs, nothing leaves the device.** The popover adds no
  capability; the iCloud line is a static stub string; the only bytes that move are the existing
  gated paste's. The capturing pulse and the count carry no content.
- **The shared `ClosureMenuItem` is untouched.** The status item moves off `statusItem.menu` to a
  button action, but `ClosureMenuItem` stays defined and used (the right-click fallback menu), so
  ui-07's `RowMenuPresenter` keeps compiling against it.

## Non-goals

- **Sync-busy and the sparkle "update" badge are STUBS.** `syncBusy` and `updateAvailable` are
  modeled and mapped to icons, but never set true in v1: CloudKit sync (feature-12) is blocked on
  provisioning and update notes (ui-10) are not built. Their setters are the seam those plans
  flip. The icon-state test asserts they map to the right badge WHEN set, not that anything sets
  them.
- **"What's New" is hidden, not built.** ui-10 owns the update-notes surface and the
  `lastSeenVersion` field; until then the entry and the sparkle badge do not appear (the ui-07
  hidden-not-disabled rule). This plan does not add a version-tracking field.
- **The iCloud status line is cosmetic.** It renders `cloudStatusText` ("Synced") + a placeholder
  last-sync line; feature-12 makes it real. No "last sync N devices" data exists.
- **The popover is NOT a second history list.** It shows ONLY the single last clip + commands;
  browsing/searching/pasting older items stays the ⌥⌘V panel's job. No multi-row list, no search
  field, no per-row menu in the popover.
- **Pause gets no icon badge in v1.** The ux #1 icon mock shows only capturing/locked/sync/update;
  paused state is the quick-row Pause/Resume label, fed to the controller as today.
- **No live count subscription.** The count refreshes on launch + capture + popover-open; a
  store-level change publisher is not introduced (none exists, and the poll callback is the one
  place the app learns of a capture).

## Test plan

XCTest, zero sleeps, awaitable handles / injected seams (fix-03 style). The icon-state model and
the popover model are pure and test without AppKit image composition; the count is a Core query
test on the existing store+query harness; the impure edges (NSImage composition, the
`button.image` assignment, the `popoverDidShow` sharing-type set, the NSPopover show) are
review/live verified.

### `MenuBarIconStateTests.swift` (new, UI target, ~10 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testIdleWhenNothingActive` | all-false → `.idle`, base `doc.on.clipboard`, no badge |
| 2 | `testCapturingBadge` | `capturing: true` → `.capturing`, green-tinted top-trailing badge |
| 3 | `testLockedBadge` | `locked: true` → `.locked`, neutral lock badge, bottom-trailing |
| 4 | `testLockedBeatsCapturing` | both true → `.locked` (precedence: the user must see the lock) |
| 5 | `testCapturingBeatsSyncAndUpdate` | capturing + syncBusy + updateAvailable → `.capturing` |
| 6 | `testSyncBusyBadgeWhenSet` | `syncBusy: true` (no higher signal) → `.syncBusy`, accent arrow |
| 7 | `testUpdateAvailableBadgeWhenSet` | `updateAvailable: true` only → `.updateAvailable`, indigo sparkle |
| 8 | `testPausedDoesNotChangeIcon` | `paused: true`, all else false → `.idle` (paused is a quick-row label, not a badge) |
| 9 | `testSymbolBaseIsStableAcrossStates` | every state keeps base `doc.on.clipboard` (glyph never jumps) |
| 10 | `testPulseSchedulerRevertsToIdle` | a controller-level pulse test via the injected spy scheduler: `pulseCapture()` → state capturing; fire the spy → state idle (the pulse is state-pure; the timer is the spy) |

### `MenuBarPopoverModelTests.swift` (new, UI target, ~7 cases)

Reuses the VM mask helpers (`maskedDisplay`/`isSecretShaped`) and the row factories from the
existing harnesses.

| # | Test | Locks in |
|---|---|---|
| 1 | `testTextLastClipShowsPreview` | a plain text row → `maskedDisplay` returns `.text(preview)` for the popover (renders content) |
| 2 | `testCredentialLastClipIsMasked` | a `.credential` row → `.masked` (the popover never shows a secret's plaintext, same gate as a row) |
| 3 | `testRecordingMasksEveryLastClip` | `isMaskedForRecording: true` on a plain row → `.masked` (a live recording hides the menu-bar clip too) |
| 4 | `testEmptyHistoryHidesLastClipBlock` | `lastClip == nil` → the model's last-clip block is absent (only quick row + commands) |
| 5 | `testQuickRowReflectsPausedLabel` | `paused: true` → the quick row's Pause control reads "Resume" (live state, not stale) |
| 6 | `testLockedStateInModel` | `isLocked: true` flows into the model (drives the icon's lock badge via updateState) |
| 7 | `testCountAndCloudStatusRender` | the header shows `itemCount`; the iCloud line shows `cloudStatusText` ("Synced" stub) |

### `HistoryQueryCountTests.swift` (new, Core, on the store+query harness, ~4 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testCountMatchesVisibleRows` | N inserted, no TTL → `count(now:) == N` (and equals `recent(now:).count`) |
| 2 | `testCountExcludesExpiredUnpinned` | an expired unpinned row is NOT counted (the gate, same as `recent`) |
| 3 | `testCountIncludesPinnedPastTTL` | a pinned row past its `expires_at` IS counted (pin exemption holds for the header too) |
| 4 | `testCountIsMetadataOnly` | counting a credential-only store returns the right number with no decrypt (review: the SQL has no payload join); a `0`-row store returns `0`, not nil |

Suite count: 372 → **≈393** (10 + 7 + 4 = 21 new). The exact figure may shift a case or two
during implementation; green is the bar. Expected ripple: none in the existing suite. The
`updateState` signature grows, but its only caller is `AppDelegate` (and `togglePause`), both
updated here; no test constructs `MenuBarController` today (no `MenuBar*` tests existed), so the
init's new defaulted `pulse:` param and the widened `updateState` break nothing.

### Verified by review / live pass, not unit test

- **The popover's screen-capture exclusion** (`popoverDidShow` sets `sharingType` from
  `ScreenCapturePolicy`): review checks it reads the policy and never a literal; the live pass
  confirms a screen recording does NOT capture the popover in a release-shaped build (and DOES
  with the debug opt-in, the automation path).
- **The NSImage layered composition** (base template + tinted corner badge, Dark-Mode/Increase-
  Contrast safe): the `(base, badge)` mapping is unit-tested; the actual image build and
  `button.image` assignment are review + live verified (the badge reads correctly under Liquid
  Glass).
- **The click model** (left = popover toggle, right = fallback menu): review confirms the move
  off `statusItem.menu` and the `sendAction(on:)` mask; the live pass confirms left-click opens
  the popover and a chosen action closes it, right-click pops the minimal menu, and neither
  reinstates the during-tracking firing fix-01 removed.
- **The one-tap Paste routing**: review traces `pasteLastClip()` → `paste(rowID:)` →
  `deliverGated` (gate before decrypt, ConcealedType on the write); the live pass pastes a
  credential last clip (Touch ID prompt, then the clip lands, no re-capture).

## UI-verification note

This loop runs **no live automation** (the standing preference: for UI plans, ask before running
the `copynest-ui-automation` live pass; the user often verifies the UI themselves). Hand the
visual popover + icon-state check to the user. The headless surfaces (icon-state model, popover
model masking, the count query) are fully unit-covered above; the visual/impure edges below need
the live menu bar.

**User live checklist:**

1. The status item shows the clipboard glyph; copy something → a brief (~150 ms) green pulse
   badge on a real commit; nothing pulses on a duplicate/skipped copy.
2. Left-click the icon → the rich popover drops under it: the last clip (masked if it is a
   credential or while a recording is live) with a one-tap Paste, the Pause · Lock · Settings
   quick row, the "CopyNest · N items" header with the REAL count, Open history, the iCloud
   "Synced" line, About, Quit. No What's New entry yet.
3. Paste on the last clip → it pastes into the previously focused app and the popover closes; a
   credential last clip prompts for Touch ID first and is re-placed ConcealedType (CopyNest does
   not re-capture it).
4. Lock from the quick row (or ⌃⌥⌘L) → the icon gains a gray lock badge; reopen the popover →
   reflects locked; unlocking clears the badge.
5. Start a screen recording → open the popover → the last clip is masked (no plaintext leaks to
   the recording), same as the panel.
6. Right-click the icon → a small fallback menu (Open history, Settings, Quit) appears.
7. Pause from the quick row → the header count stays correct (not zeroed), the quick row label
   flips to Resume.

## Done-criteria checklist

Restated from `ui-08-menubar-icon-popover.md` "Done when":

- [ ] **The icon reflects capturing / locked / sync / update.** *Verify:* the pure
      `MenuBarIconState` matrix (MenuBarIconStateTests 1-10, incl. precedence + the pulse
      revert); locked/capturing live, sync/update stubbed (mapped-when-set, never set in v1);
      live checks 1 + 4.
- [ ] **Clicking it opens the popover with the last clip and quick row.** *Verify:* the
      click-model switch + popover host (review) + the popover model masking
      (MenuBarPopoverModelTests 1-7); live checks 2-3, 5-7. Lock/Pause/Settings live ONLY in the
      quick row (decision 6, the mock).
- [ ] **The menu-bar header count is live (the cross-cutting fix).** *Verify:*
      `HistoryQuery.count` (HistoryQueryCountTests 1-4) + the `refreshMenuBarCount` feed on
      launch / capture / popover-open (review) + live checks 2, 7.
- [ ] **The last clip masks credentials; one-tap Paste gates + stamps ConcealedType.** *Verify:*
      MenuBarPopoverModelTests 2-3 (masking) + the paste-routing review + live checks 3, 5.
- [ ] **The popover is screen-capture-excluded like the panel.** *Verify:* the `popoverDidShow`
      `ScreenCapturePolicy` set (review) + live check 5.
- [ ] **`swift build` and `swift test` green (≈393), zero warnings.**

## Risks / open questions

1. **Setting `sharingType` on the popover's backing window.** `NSPopover` owns its window
   lazily; the set must land after the window exists (`popoverDidShow`). If a frame is ever
   presented before the delegate fires (not observed on macOS 15, but theoretically possible), a
   sliver of the last clip could be capturable for one frame. Mitigation if the live pass shows
   it: pre-create the hosting window via a borderless `NSWindow` set `.none` at construction and
   present the popover content there (decision 1's rejected alternative, promoted only if needed).
   The masked case (a credential) is unaffected regardless: it never carries plaintext.
2. **The capturing pulse trigger.** The recommended v1 fires the pulse when
   `HistoryQuery.count` GREW between poll callbacks (a real commit), avoiding a Core change. A
   rapid burst of captures could coalesce pulses (the count jumps by >1, one flash); acceptable
   (the badge is a "something landed" hint, not a counter). If a per-commit flash is wanted, add
   the optional `onCommit` seam to `CaptureCoordinator` (named in Step 5) and drive the pulse off
   it; the count-grew heuristic is the lower-risk default.
3. **Popover vs the ⌥⌘V panel focus.** The popover is `.transient` (click-outside dismisses).
   Opening it does not change the panel's behavior; ⌥⌘V still drives the panel. If both are open
   at once (popover + panel), the popover's Paste and the panel both route through the same gated
   path, so there is no double-paste risk, but the popover closing on its own action keeps the
   surfaces from fighting. Confirm in the live pass that opening the popover while the panel is up
   is sane (expected: independent surfaces).
4. **The fallback menu's `performClick`/`popUp` placement** is cosmetic; the right-click menu's
   correctness is its three routed commands, not where it lands. Adjust from the live pass.
5. **`What's New` and the sparkle badge are dark until ui-10.** A reviewer may expect them; the
   hidden-not-disabled choice (ui-07 precedent) is deliberate, and the icon test asserts the
   sparkle maps correctly WHEN `updateAvailable` is set, so ui-10 only has to flip the flag and
   add the entry.
6. **The widened `updateState` signature** is a one-call-site change today (AppDelegate +
   togglePause). If a future caller appears, the new params should stay required (the header
   genuinely needs all of them); no defaulting that could silently pass a stale `isLocked` or a
   nil last clip.
7. **`cloudStatusText` is a VM stub.** The popover reads it through the app; when feature-12
   lands a real status, the popover updates for free (it renders whatever the model carries). No
   popover change needed then beyond the live last-sync line.

---
*Generated: 2026-06-13 00:00:00*
*Based: docs/plan/ui-08-menubar-icon-popover.md, docs/plan/PROGRESS.md (the "Discovered cross-cutting gaps" → stale menu-bar count flagged for ui-08; feature-05 isLocked/lockNow/deliverGated/panic + the menu-bar-icon Non-goal deferring the locked icon here; ui-07 ClosureMenuItem shared with RowMenuPresenter + the hidden-not-disabled rule; infra-02/ui-07 ConcealedType + poller-skip + copyToClipboard; ui-06 PanelWindow + ScreenCapturePolicy screen-capture exclusion; fix-01 the during-menu-tracking action firing + the capture-observability poll callback; fix-03 injected-scheduler determinism), docs/ui-design.md §5, docs/feature-implementation.md §9 + §2 area E, docs/ui/ux-design.html #1 (the popover mock: last clip + Paste, Pause·Lock·Settings quick row, count header, Open history, iCloud line, What's New NEW badge, About, Quit; the icon badges green/gray/accent/indigo), CLAUDE.md §5/§6/§7, source at HEAD bb0f405: Sources/CopyNestUI/MenuBar/MenuBarController.swift (NSStatusItem + NSMenu + updateState + ClosureMenuItem), Sources/CopyNestApp/AppDelegate.swift (copy/setTTL/paste/lockNow/togglePause/openSettings/showOrToggleStrip/showAbout + the poll callback + bootstrap), Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift (isLocked, cloudStatusText, deliverGated, copyRow, maskedDisplay, isSecretShaped, availableTransforms), Sources/CopyNestCore/Storage/HistoryQuery.swift (recent/pasteRequest/fullPreview, notExpiredCondition, no count() exists), Sources/CopyNestUI/Panel/PanelWindow.swift + Sources/CopyNestCore/Security/ScreenCapturePolicy.swift (the sharingType .none protection), Sources/CopyNestCore/Models/PasteboardMarkers.swift (ConcealedType/source), Sources/CopyNestUI/Panel/RowMenuPresenter.swift (the ClosureMenuItem dependency), Tests/CopyNestUITests/ (no MenuBar tests yet; RowMenu*/HistoryPanel* harnesses); format model: docs/plan/ui-07-row-action-menu-detailed.md and docs/plan/feature-05-lock-touchid-panic-detailed.md*
*Prompt: Expand the ui-08 light plan into an implementation-ready plan: a pure MenuBarIconState enum (idle/capturing/locked/syncBusy/updateAvailable, locked>capturing>sync>update precedence) mapped to a layered SF Symbol image with a ~150ms capture pulse via an injected scheduler seam (state pure-testable, animation not); an NSPopover hosting a SwiftUI MenuBarPopoverContent that renders the last clip through the existing maskedDisplay gate (credential/recording masked, no new decrypt), a one-tap Paste routed through the shipped deliverGated->onPaste->PasteCoordinator.paste funnel (Touch ID + ConcealedType for secrets), a quick row (Pause·Lock·Settings), the live count header, Open history, the iCloud stub line, About, Quit, with What's New hidden until ui-10; the popover's backing window screen-capture-excluded through ScreenCapturePolicy exactly like PanelWindow; the stale-count fix via a metadata-only HistoryQuery.count(now:) fed on launch/capture/popover-open; the click-model switch from statusItem.menu to statusItem.button.action (left=popover, right=minimal fallback menu using the shared ClosureMenuItem); and a ~21-case test plan growing the suite from 372 to ≈393.*
