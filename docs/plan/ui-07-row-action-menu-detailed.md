# UI 07 · Row action context menu: detailed implementation plan

**Track:** UI  **Order:** 13  **Status:** Done* (2026-06-13; user live pass pending)  **Depends on:** ui-03 (the pin/delete/paste VM methods and `on*` callbacks the menu reuses), infra-02 (the paste path + ConcealedType marker), feature-05 (the `requestPaste` gated funnel, `isLocked`, `isSecretShaped`), ui-05 (`togglePeek`/`loadDetail` for Show details), fix-02/fix-03 (the `expires_at` machinery Set TTL rides on)
**Companion to:** `docs/plan/ui-07-row-action-menu.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (12373c6). It names the exact files,
the pure menu model, the two render surfaces, the one new pasteboard write, the one new
store write, and the routing of every entry through the existing gated paths. One
sentence frames the design: **a pure `RowMenuModel` (entries + visibility per row state,
unit-tested as a matrix) is rendered twice, by SwiftUI `.contextMenu` for ⌃click /
right-click and by an AppKit `NSMenu` popped from the key monitor for ⌘., and every
entry dispatches through `performMenuAction` into the VM methods that already exist,**
so the menu adds convenience, not a new mutation or decrypt surface.

## Overview

What exists at HEAD that this plan builds on:

- The footer already advertises "⌘. actions" (`HistoryPanelView.footer`), wired by
  nothing. The row has a body `.onTapGesture` and the ui-03 inline
  Paste · Pin · Delete cluster (plus the feature-05 reveal eye); there is no
  `.contextMenu` anywhere.
- `HistoryPanelViewModel` already has every fast-path action the menu needs:
  `pasteRow(id:asPlainText:)` (which funnels through the feature-05 `requestPaste`
  gate), `togglePin(rowID:)`, `delete(rowID:)`, `togglePeek()`/`loadDetail(for:)`,
  `setSettings(_:)` (publish + persist + fan-out), `isLocked`, and the shared
  `isSecretShaped(_:)` predicate.
- `requestPaste(id:asPlainText:)` is THE paste chokepoint: secret-shaped rows consult
  `AuthGating` when `requireTouchIDForCredentials` is on; a revealed row skips the
  second prompt; fail closed on a nil gate. The menu's Paste entries MUST land here,
  and the new Copy entry gets the same treatment (decision 4).
- `PasteCoordinator.writeToPasteboard(_:mode:)` already stamps
  `org.nspasteboard.ConcealedType` when `request.concealed` is set and
  `org.nspasteboard.source` for attribution, and `paste(...)` reports the written
  changeCount to the poller so a self-write is not re-captured. Copy-without-pasting
  is that write minus the app re-activation and the synthesized ⌘V.
- `AppSettings.deniedBundleIDs` is plumbed end to end: `CaptureCoordinator.handle`
  skips denied sources before any content read, the Capture tab lists/removes
  entries, and `update(settings:)` persists and pushes new settings to the
  coordinator. "Never capture from this app" is one `Set` insert away.
- The `items.expires_at` column is fully enforced (fix-02/fix-03): `notExpiredCondition`
  hides expired unpinned rows in every content query, `purgeExpired` deletes ciphertext
  on the capture and panel-open cadences, and the open panel re-derives one expiry
  reload from the loaded rows after every `reload()`. A per-row `expires_at` UPDATE
  slots into that machinery with zero predicate changes (decision 5).
- `HistoryQuery.fullPreview(for:now:)` is the gated decrypt-for-display read (expiry
  gate, then `shouldMaskPreview` before any ciphertext). Open URL reuses it (decision 6).
- `HistoryRow` carries `primaryType`, `pinned`, `sourceBundleID`, `sourceAppName`,
  `expiresAt`: everything the menu model needs for visibility and titles. `.link` is
  assigned from the `public.url` pasteboard UTI at capture.

The binding rules this plan inherits:

- **feature-05:** every content-touching action on a secret-shaped row consults the
  gate; `isSecretShaped` is the one secret-shape predicate; security-state guards live
  at the data entry point, not only at UI callers (the S1 lesson); locked implies
  wiped, and the locked panel passes only ⎋/↩ through the key monitor.
- **infra-02:** any path that re-places a secret on the pasteboard stamps
  ConcealedType, sets `org.nspasteboard.source`, and reports its changeCount to the
  poller skip.
- **fix-02/fix-03:** `notExpiredCondition` is the one expiry predicate; `>=` filter
  pairs with `<` purge; pinned rows survive TTL everywhere; the expiry-reload schedule
  re-derives from `allRows` after every reload.
- **ui-03:** the VM exposes thin methods, mutation goes app-side through `on*`
  callbacks, the store is the single writer, actions act on `row.id`, never on
  `row.preview`.
- **fix-03:** determinism via injected seams and awaitable internal task handles;
  zero sleeps in tests.

### The nine decisions, locked

1. **Wired vs hidden, entry by entry.** Nine of the fourteen light-plan entries ship
   wired: Paste, Paste as plain text, Copy without pasting, Pin/Unpin, Set TTL
   (submenu), Open URL (link rows only), Never capture from this app, Show details,
   Delete. Five are HIDDEN, not stubbed-disabled: Add tag (no tag feature exists
   anywhere), Move to Secure (no secure store; feature-10/11 territory), Edit before
   paste (no editor), Paste with transform (feature-06, the very next plan, adds its
   own entry), Save to file (needs `NSSavePanel` plus a deliberate
   plaintext-on-disk policy decision; deferring the feature IS the security call).
   Hidden over disabled: the ui-01 disabled+"coming soon" pattern was for Settings
   toggles, where the control is the future surface and the layout must not jump; it
   was also retired as each toggle went live, and the ui-03 review restated the
   principle as "the codebase forbids no-op switches". macOS menus follow the
   opposite convention: disabled means "not applicable to this item right now"
   (exactly how Open URL behaves on a non-link row, by absence), not "not built".
   A 14-item menu with five permanently dead rows misadvertises the product. The
   light plan explicitly allows "stub or hide"; the done criterion's "clearly
   pending" is satisfied by the doc sync (step 8) marking the five entries and their
   owning plans, plus the model test that locks the hidden set.
2. **The menu model: `RowMenuModel` (new, pure, `CopyNestUI/Panel`).**
   `sections(for row: HistoryRow, isLocked: Bool) -> [[RowMenuEntry]]` returns the
   menu as data: sections (rendered with separators between them) of entries carrying
   a stable `id`, `title`, `systemImage`, `isDestructive`, a display-only `keyHint`,
   a `RowMenuAction`, and an optional submenu (Set TTL). Visibility logic lives ONLY
   here: Open URL iff `primaryType == .link && !isSecretShaped(row)`, Never capture
   iff `sourceBundleID != nil`, Pin/Unpin title from `row.pinned`, empty while
   locked. It needs no `AppSettings` input (gating by `requireTouchIDForCredentials`
   is the funnel's job at action time, not a visibility question). It lives in the UI
   layer next to `RowAppearance` because it reads `isSecretShaped` (UI) and exists
   for the panel; everything in it is `internal`, like `RowAppearance`. This model is
   where the matrix gets unit-tested.
3. **⌘. pops an AppKit `NSMenu` rendering the SAME model.** SwiftUI cannot open a
   `.contextMenu` programmatically, so the keyboard path is honest AppKit:
   `RowMenuPresenter.popUp(sections:at:in:onAction:)` builds an `NSMenu` from the
   model and pops it at the selected row (frame tracked via a `PreferenceKey` on the
   selected row's background; fallback point under the header when the selected row
   is scrolled out of the lazy list). ⌃click / right-click use SwiftUI's native
   `.contextMenu` rendering the model through `RowContextMenuContent`. Two renderers,
   one model, one dispatch (`performMenuAction`), so entries, visibility, and routing
   cannot drift between the surfaces. The pop is dispatched async so the key monitor
   returns before the menu's tracking loop starts.
4. **Copy without pasting is gated like paste and stamps ConcealedType.** A copy of a
   credential puts the same plaintext on the same system pasteboard as a paste; the
   only difference is who presses ⌘V. So `copyRow(id:)` routes through the SAME
   funnel shape: `requestPaste` is refactored (behavior-preserving) into a shared
   `deliverGated(id:reason:deliver:)` used by both, with the copy reason "copy a
   stored credential". Revealed rows skip the second prompt, nil gate fails closed,
   non-secrets never prompt, exactly the paste rules. The app-side `copy(rowID:)`
   reads `query.pasteRequest(for:)` (expiry-gated, carries `concealed`) and calls a
   new thin `PasteCoordinator.copyToClipboard(_:)`: `writeToPasteboard` (ConcealedType
   and source markers come free) + the poller changeCount skip, with NO
   `restoreActiveApp` and NO `AutoPaster.sendCommandV()`. The panel hides after a
   copy, same as a successful paste.
5. **Set TTL ships, as a thin write.** The store gains
   `ClipStore.setExpiry(_:id:)`, one UPDATE mirroring `setPinned`, on the concrete
   class only (NOT on `ClipStoring`: that protocol is the capture seam, capture never
   sets per-row TTLs, and adding it would force every capture-test fake to implement
   an unused method; `AppDelegate` already holds the concrete `ClipStore`). Choices:
   1 hour / 1 day / 7 days / 30 days / Keep forever, counted **from now** ("keep this
   one more hour"), not from `capturedAt`, so a choice can never make a row vanish
   the instant it is applied. Everything downstream already works: the query gate
   reads the new value on the next reload, `refreshPanelIfNeeded()` re-derives the
   panel's expiry schedule, purge deletes at the new boundary, and pinned rows ignore
   `expires_at` by the existing predicate. "Keep forever" (NULL) on a credential is
   the same explicit-user-keep power that pinning already grants (flagged in Risks).
   No "reset to category default" option in v1 (it would recompute from `capturedAt`
   and could expire the row immediately, the exact surprise from-now avoids).
6. **Open URL: link rows only, via the gated `fullPreview`, http/https only, no auth
   prompt.** Visibility (model): `primaryType == .link && !isSecretShaped(row)`, so
   a secret-shaped link row never offers it. The read (VM `openLinkRow(id:)`): reuse
   `query.fullPreview(for:now:)`, which carries BOTH gates (expiry, then mask before
   decrypt), so even a raced state change fails closed (`.masked` or nil yields
   nothing); no new Core read. Parse with the pure
   `openableURL(from:)`: trim, `URL(string:)`, allow ONLY http/https (a clipboard
   string must not be able to fire arbitrary URL-scheme handlers like `file:` or app
   schemes). Open via an injected `urlOpener` (defaults to `NSWorkspace.shared.open`,
   tests inject a spy), then `close()` the panel (the browser takes focus anyway).
   No auth gate: the row is non-secret by visibility AND by the read's own mask gate.
   v1 limitation, accepted: the URL comes from the plain-text payload; a row carrying
   only a `public.url` payload with no plain text no-ops (typical browser copies
   carry both).
7. **Never capture from this app: immediate, consent-by-click, through the settings
   path.** `neverCaptureFrom(rowID:)` looks up the row's `sourceBundleID` in
   `allRows`, inserts it into `settings.deniedBundleIDs`, and writes through
   `setSettings` so the change publishes, persists (`SettingsStore`), and reaches the
   live `CaptureCoordinator` via `update(settings:)`, all existing plumbing. The menu
   click is the consent (user-initiated, reversible in Settings → Capture). It blocks
   FUTURE captures only; existing rows from that app stay (deleting them is a
   different, destructive action the mock does not include).
8. **Show details: select, and open the peek when the pane is off. Idempotent.**
   Pane on: selecting the row IS showing the detail (the pane follows `selectedID`),
   so `showDetails(rowID:)` just selects. Pane off: select, then open the peek for
   that row (`peekedID = id; loadDetail(for: id)`) WITHOUT the Space toggle
   semantics: invoking Show details on an already-peeked row keeps it open. Reuses
   the ui-05 surfaces and the `selectedID` didSet seam; no new detail path.
9. **Locked and recording behavior.** Locked: the menu cannot appear, three layers
   deep. The locked panel renders `LockView` (no rows, so no `.contextMenu` exists);
   the ⌘. handler sits in the key monitor BELOW the locked branch (which passes only
   ⎋/↩); and `RowMenuModel.sections` returns `[]` while `isLocked` with
   `performMenuAction` guarding `!isLocked` (defense in depth, both tested). While
   `isMaskedForRecording`: the menu opens and every entry works, consistent with
   shipped behavior (paste and the inline cluster work under the mask today). The
   menu itself renders no clip content (titles are static; the Never-capture title
   shows the app name, metadata the row already displays); Show details renders
   through `detailDisplay`, which masks under recording. No special-casing.

## The fourteen entries, exactly

| # | Light-plan entry | v1 state | Visibility | Routing |
|---|---|---|---|---|
| 1 | Paste | **Wired** | always | `pasteRow(id:asPlainText:false)` → `requestPaste` funnel |
| 2 | Paste as plain text | **Wired** | always (matches ⌥↩, which also no-ops on a text-free row) | `pasteRow(id:asPlainText:true)` → funnel |
| 3 | Copy without pasting | **Wired** (new, thin) | always | `copyRow(id:)` → `deliverGated` → `onCopy` → `copyToClipboard` |
| 4 | Pin / Unpin | **Wired** | always; title flips on `row.pinned` | `togglePin(rowID:)` (ui-03 path) |
| 5 | Add tag… | **Hidden** | n/a | no tag feature exists; future tags plan adds the entry |
| 6 | Set TTL… (submenu) | **Wired** (new, thin) | always | `setTTL(rowID:choice:)` → `onSetTTL` → `ClipStore.setExpiry` |
| 7 | Move to Secure | **Hidden** | n/a | no secure store (feature-10/11 territory) |
| 8 | Edit before paste… | **Hidden** | n/a | no editor exists |
| 9 | Paste with transform | **Hidden** | n/a | feature-06 (next plan) adds its entry with the engine |
| 10 | Save to file… | **Hidden** | n/a | needs NSSavePanel + a plaintext-on-disk policy; deliberate deferral |
| 11 | Open URL | **Wired** | `.link` AND not secret-shaped | `openLinkRow(id:)` → gated `fullPreview` → http/https only |
| 12 | Never capture from "App" | **Wired** | `sourceBundleID != nil` | `neverCaptureFrom(rowID:)` → `setSettings` (persist + fan-out) |
| 13 | Show details | **Wired** | always | `showDetails(rowID:)` → select (+ peek when pane off) |
| 14 | Delete | **Wired** | always; destructive role, own section | `delete(rowID:)` (ui-03 path, FK-cascades ciphertext) |

Section layout (separators between sections, matching the ux #6 mock minus the hidden
rows): [Paste, Paste as plain text, Copy without pasting] · [Pin/Unpin, Set TTL ▸] ·
[Open URL](link rows) · [Never capture from "App", Show details] · [Delete].

Shortcut hints are shown ONLY for keys that really work in the panel today: ↩ on
Paste and ⌥↩ on Paste as plain text. No ⌘P / ⌫ hints; ui-02 deliberately removed
dead key advertisements, and those keys are not bound (binding them is separate
polish, named in Non-goals).

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Panel/RowMenuModel.swift` **(new)** | `RowMenuAction`, `RowMenuTTL`, `RowMenuEntry`, `RowMenuModel.sections(for:isLocked:)`: the pure menu-as-data model |
| `Sources/CopyNestUI/Panel/RowMenuPresenter.swift` **(new)** | `RowContextMenuContent` (SwiftUI renderer for `.contextMenu`) + `RowMenuPresenter` / `ActionMenuItem` (AppKit `NSMenu` renderer for ⌘.) |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | `deliverGated` refactor of `requestPaste`; new `copyRow`, `setTTL`, `neverCaptureFrom`, `showDetails`, `openLinkRow`, `openableURL`, `performMenuAction`; new defaulted init params `onCopy:`, `onSetTTL:`, `urlOpener:`; `openURLTask` handle cancelled in `wipeInMemoryPlaintext` and `panelDidHide` |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | `.contextMenu` on the row; selected-row frame `PreferenceKey`; ⌘. in the key monitor + `presentActionMenu(in:)` |
| `Sources/CopyNestCore/Security/PasteCoordinator.swift` | `copyToClipboard(_:)`: write + markers + poller skip, no activation, no ⌘V |
| `Sources/CopyNestCore/Storage/ClipStore.swift` | `setExpiry(_:id:)`: one UPDATE, concrete class only |
| `Sources/CopyNestApp/AppDelegate.swift` | `copy(rowID:)`, `setTTL(rowID:interval:)`, wire `onCopy`/`onSetTTL` into the VM construction |
| `docs/ui-design.md` §6.4 | status PLANNED → SHIPPED-PARTIAL; list wired vs pending entries |
| `docs/feature-implementation.md` | "Row action context menu (⌘.)" status row → Shipped (partial: 9 of 14 entries) |
| `Tests/CopyNestUITests/RowMenuModelTests.swift` **(new)** | the entry matrix (12 cases) |
| `Tests/CopyNestUITests/RowMenuActionTests.swift` **(new)** | routing + the new VM actions (18 cases) |
| `Tests/CopyNestCoreTests/PasteCoordinatorTests.swift` | `copyToClipboard` contract (3 cases) |
| `Tests/CopyNestCoreTests/ClipStoreExpiryTests.swift` **(new)** | `setExpiry` semantics against the query gate and purge (4 cases) |

Untouched on purpose: `QuickStripView.swift` (no menu in the strip, see Non-goals),
`HistoryRowView.swift` (the `.contextMenu` attaches in `rowList`, where the VM is in
scope; the row view stays callback-only), `PanelWindow.swift`, `CaptureCoordinator.swift`
(the denied-source skip already exists), the footer (the "⌘. actions" affordance is
already there and now becomes true).

## Implementation steps

### Step 1: `RowMenuModel.swift` (the pure model)

`Sources/CopyNestUI/Panel/RowMenuModel.swift`, GPL header as usual. Everything
`internal` (the `RowAppearance` precedent; the panel is the only client and tests use
`@testable`).

```swift
/// What a menu entry does when picked. Every case routes through
/// HistoryPanelViewModel.performMenuAction into an EXISTING action method; the menu
/// adds no mutation or decrypt path of its own beyond the ones this plan defines
/// (copyRow / setTTL / openLinkRow).
enum RowMenuAction: Equatable {
    case paste
    case pastePlainText
    case copyWithoutPasting
    case togglePin
    case setTTL(RowMenuTTL)
    case openURL
    case neverCaptureFromApp
    case showDetails
    case delete
}

/// The Set TTL choices: a fresh countdown FROM NOW ("keep this one more hour"), never
/// from capturedAt, so applying a choice can never expire the row on the spot.
/// `forever` (nil) clears the TTL, the same explicit-keep power as pinning.
enum RowMenuTTL: String, CaseIterable, Equatable {
    case oneHour, oneDay, sevenDays, thirtyDays, forever

    var interval: TimeInterval? {
        switch self {
        case .oneHour: return 3600
        case .oneDay: return 86_400
        case .sevenDays: return 7 * 86_400
        case .thirtyDays: return 30 * 86_400
        case .forever: return nil
        }
    }

    var title: String {
        switch self {
        case .oneHour: return "1 hour"
        case .oneDay: return "1 day"
        case .sevenDays: return "7 days"
        case .thirtyDays: return "30 days"
        case .forever: return "Keep forever"
        }
    }
}

/// One rendered menu entry. `keyHint` is DISPLAY-ONLY (the panel key monitor owns the
/// real bindings) and appears only on entries whose keys actually work today (↩ / ⌥↩),
/// per the ui-02 no-dead-hints rule. A non-empty `submenu` makes this a submenu parent
/// (`action` nil).
struct RowMenuEntry: Identifiable, Equatable {
    let id: String
    let title: String
    let systemImage: String
    var isDestructive: Bool = false
    var keyHint: KeyHint? = nil
    var action: RowMenuAction? = nil
    var submenu: [RowMenuEntry] = []

    enum KeyHint: Equatable {
        case returnKey       // ↩
        case optionReturn    // ⌥↩
    }
}

/// One row's action menu, as data. Pure so the matrix (which entries show for which
/// row shape/state) unit-tests without SwiftUI or AppKit, and so the .contextMenu and
/// the ⌘. NSMenu render IDENTICAL menus from one source. Entries whose backing feature
/// does not exist yet (tags, transform, secure store, edit, save-to-file) are not
/// modeled at all: hidden, not disabled. The owning plans add them.
enum RowMenuModel {
    /// Sections in display order; renderers put a separator between sections.
    /// Empty while locked: the locked panel renders no rows and the ⌘. handler sits
    /// behind the lock gate, so this is defense in depth, not the primary barrier.
    static func sections(for row: HistoryRow, isLocked: Bool) -> [[RowMenuEntry]] {
        guard !isLocked else { return [] }
        var sections: [[RowMenuEntry]] = []

        sections.append([
            RowMenuEntry(id: "paste", title: "Paste",
                         systemImage: "arrow.right.doc.on.clipboard",
                         keyHint: .returnKey, action: .paste),
            RowMenuEntry(id: "paste-plain", title: "Paste as plain text",
                         systemImage: "doc.plaintext",
                         keyHint: .optionReturn, action: .pastePlainText),
            RowMenuEntry(id: "copy", title: "Copy without pasting",
                         systemImage: "doc.on.doc", action: .copyWithoutPasting)
        ])

        sections.append([
            RowMenuEntry(id: "pin",
                         title: row.pinned ? "Unpin" : "Pin",
                         systemImage: row.pinned ? "pin.slash" : "pin",
                         action: .togglePin),
            RowMenuEntry(id: "ttl", title: "Set TTL", systemImage: "timer",
                         submenu: RowMenuTTL.allCases.map {
                             RowMenuEntry(id: "ttl-\($0.rawValue)", title: $0.title,
                                          systemImage: "timer", action: .setTTL($0))
                         })
        ])

        // Open URL only for link rows that are not secret-shaped: a redacted or
        // credential-labelled link must not offer a content-reading action. The read
        // itself (fullPreview) still fail-closes if this races a state change.
        if row.primaryType == .link, !isSecretShaped(row) {
            sections.append([
                RowMenuEntry(id: "open-url", title: "Open URL",
                             systemImage: "arrow.up.right.square", action: .openURL)
            ])
        }

        var info: [RowMenuEntry] = []
        if let bundleID = row.sourceBundleID {
            let appName = row.sourceAppName ?? bundleID
            info.append(RowMenuEntry(id: "never-capture",
                                     title: "Never capture from \u{201C}\(appName)\u{201D}",
                                     systemImage: "nosign", action: .neverCaptureFromApp))
        }
        info.append(RowMenuEntry(id: "details", title: "Show details",
                                 systemImage: "info.circle", action: .showDetails))
        sections.append(info)

        sections.append([
            RowMenuEntry(id: "delete", title: "Delete", systemImage: "trash",
                         isDestructive: true, action: .delete)
        ])
        return sections
    }
}
```

Notes the implementer should not re-litigate: the model takes no `AppSettings` (the
credential gate is an action-time decision owned by the funnel, not a visibility
question; nothing else in the menu depends on settings). Titles use curly quotes
around the app name, matching the mock. `keyHint` is an enum, not a display string,
so each renderer maps it to its native form.

### Step 2: the VM: shared gate funnel, new actions, one dispatch

`Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`. The file gains
`import AppKit` (for the `NSWorkspace` default below; the file is already
`#if canImport(SwiftUI)`).

**2a. Refactor `requestPaste` into a shared funnel** (behavior-preserving for paste;
the existing 292-test suite proves it):

```swift
/// THE paste chokepoint (unchanged contract): every paste entry point funnels here.
private func requestPaste(id: UUID, asPlainText: Bool) {
    deliverGated(id: id, reason: "paste a stored credential") { [weak self] in
        self?.onPaste(id, asPlainText)
    }
}

/// "Copy without pasting" (ui-07): place the row's full content on the pasteboard
/// with NO synthesized ⌘V. A copy of a credential is exactly as sensitive as a paste
/// (same plaintext, same system pasteboard), so it shares the SAME gate funnel:
/// secret-shaped + gate on -> auth first; revealed row -> no second prompt; nil gate
/// fails closed. The app side stamps ConcealedType via the shared write path.
func copyRow(id: UUID) {
    deliverGated(id: id, reason: "copy a stored credential") { [weak self] in
        self?.onCopy(id)
    }
}

/// The one content-delivery gate (feature-05's requestPaste, generalized for ui-07's
/// copy). Non-secret rows, gate-off, and already-revealed rows deliver synchronously,
/// byte-identical to the pre-refactor paste behavior. pasteGateTask is shared by
/// paste and copy on purpose: one auth prompt in flight at a time.
private func deliverGated(id: UUID, reason: String, deliver: @escaping @MainActor () -> Void) {
    guard !isLocked else { return }
    let secretShaped = allRows.first { $0.id == id }.map(isSecretShaped) ?? false
    guard settings.requireTouchIDForCredentials, secretShaped, revealedContent[id] == nil else {
        deliver()
        return
    }
    pasteGateTask?.cancel()
    pasteGateTask = Task { [weak self] in
        guard let self, let gate = self.authGate else { return }  // fail closed for secrets
        guard await gate.authenticate(reason: reason),
              !Task.isCancelled, !self.isLocked
        else { return }
        deliver()
    }
}
```

**2b. The other new actions:**

```swift
/// "Set TTL": forward the choice's interval (nil = keep forever) to the app, which
/// owns the clock and the store write (the ui-03 pin/delete pattern). Counted from
/// NOW by the app; see the plan's decision 5.
func setTTL(rowID: UUID, choice: RowMenuTTL) {
    guard !isLocked else { return }
    onSetTTL(rowID, choice.interval)
}

/// "Never capture from X": the menu click is the consent (user-initiated, reversible
/// in Settings -> Capture). Writes through setSettings so the change publishes,
/// persists, and reaches the live CaptureCoordinator via update(settings:), all
/// existing plumbing. Blocks FUTURE captures only; rows already stored stay.
func neverCaptureFrom(rowID: UUID) {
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
func showDetails(rowID: UUID) {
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
func openLinkRow(id: UUID) {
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
    case .openURL: openLinkRow(id: rowID)
    case .neverCaptureFromApp: neverCaptureFrom(rowID: rowID)
    case .showDetails: showDetails(rowID: rowID)
    case .delete: delete(rowID: rowID)
    }
}
```

**2c. State and init.** New stored properties, following the established patterns:

```swift
/// Asks the app to copy a row to the pasteboard WITHOUT pasting (ui-07). The app
/// decrypts via pasteRequest and writes through the marker-stamping path. No-op
/// default for tests.
private let onCopy: (UUID) -> Void
/// Asks the app to set (interval from now) or clear (nil) one row's TTL. The app
/// owns the clock and the store write. No-op default for tests.
private let onSetTTL: (UUID, TimeInterval?) -> Void
/// Opens a validated URL. Production: NSWorkspace. Tests inject a spy so no test
/// ever launches a browser.
private let urlOpener: @MainActor (URL) -> Void
/// In-flight Open URL read. Internal for tests (fix-03 rule: await, never sleep).
var openURLTask: Task<Void, Never>?
```

Init grows three defaulted params after `onDelete:` (the established non-breaking
pattern; every existing call site compiles unchanged):

```swift
onCopy: @escaping (UUID) -> Void = { _ in },
onSetTTL: @escaping (UUID, TimeInterval?) -> Void = { _, _ in },
urlOpener: @escaping @MainActor (URL) -> Void = { _ = NSWorkspace.shared.open($0) },
```

**2d. Wipe and hide coverage.** `openURLTask` holds a pending decrypt, so it joins
the cancel lists: `wipeInMemoryPlaintext()` gains `openURLTask?.cancel()` (next to
`revealTask`), and `panelDidHide()` gains the same line. The feature-05 wipe
invariant ("locked implies no plaintext and no in-flight decrypt") stays whole.

### Step 3: `PasteCoordinator.copyToClipboard`

`Sources/CopyNestCore/Security/PasteCoordinator.swift`, after `paste(_:mode:autoPasteEnabled:)`:

```swift
/// Copy-without-pasting (ui-07): place the request on the pasteboard with the same
/// markers as a paste (ConcealedType for secrets, org.nspasteboard.source) and the
/// same poller skip, but with NO app re-activation and NO synthesized ⌘V. The
/// structural difference from paste(...) IS the feature; keep this method free of
/// AutoPaster forever.
public func copyToClipboard(_ request: PasteRequest) async {
    let writtenChangeCount = writeToPasteboard(request, mode: .fullFormats)
    await onPasteboardWrite(writtenChangeCount)
}
```

`writeToPasteboard` already stamps `ConcealedType` when `request.concealed` is set
and the `source` marker; nothing else changes. Full formats only: the mock's entry
is "Copy (don't paste)", and a plain-text copy variant earns its place only if a
user asks.

### Step 4: `ClipStore.setExpiry`

`Sources/CopyNestCore/Storage/ClipStore.swift`, next to `setPinned`:

```swift
/// Set or clear one row's TTL (ui-07 Set TTL). nil = keep forever, the same
/// explicit-user-keep power as pinning. Metadata-only UPDATE; the fix-02 query gate,
/// the purge cadences, and the panel's expiry reschedule all read the new value with
/// no further work. Deliberately NOT on ClipStoring: that protocol is the capture
/// seam, and capture never sets per-row TTLs.
public func setExpiry(_ expiresAt: Date?, id: UUID) async throws {
    try await dbQueue.write { db in
        try db.execute(
            sql: "UPDATE items SET expires_at = ? WHERE id = ?",
            arguments: [expiresAt?.timeIntervalSince1970, id.uuidString]
        )
    }
}
```

### Step 5: `RowMenuPresenter.swift` (the two renderers)

`Sources/CopyNestUI/Panel/RowMenuPresenter.swift` (own file: HistoryPanelView and
HistoryRowView have both hit the type-checker budget before; ui-01's lesson).

**The SwiftUI renderer** (⌃click / right-click):

```swift
/// SwiftUI rendering of RowMenuModel for the .contextMenu surface. Pure mapping:
/// every Button routes through performMenuAction; no visibility or security logic
/// lives here (the model and the VM own those).
struct RowContextMenuContent: View {
    let row: HistoryRow
    @ObservedObject var viewModel: HistoryPanelViewModel

    var body: some View {
        let sections = RowMenuModel.sections(for: row, isLocked: viewModel.isLocked)
        ForEach(Array(sections.enumerated()), id: \.offset) { index, section in
            if index > 0 { Divider() }
            ForEach(section) { entry in
                entryView(entry)
            }
        }
    }

    @ViewBuilder private func entryView(_ entry: RowMenuEntry) -> some View {
        if entry.submenu.isEmpty {
            button(for: entry)
        } else {
            Menu(entry.title) {
                ForEach(entry.submenu) { sub in entryView(sub) }
            }
        }
    }

    @ViewBuilder private func button(for entry: RowMenuEntry) -> some View {
        let base = Button(role: entry.isDestructive ? .destructive : nil) {
            if let action = entry.action {
                viewModel.performMenuAction(action, rowID: row.id)
            }
        } label: {
            Label(entry.title, systemImage: entry.systemImage)
        }
        // Display-only hints for keys the panel really binds (↩ / ⌥↩). They resolve
        // only while the menu is open, which performs the same action anyway.
        switch entry.keyHint {
        case .returnKey: base.keyboardShortcut(.return, modifiers: [])
        case .optionReturn: base.keyboardShortcut(.return, modifiers: .option)
        case nil: base
        }
    }
}
```

**The AppKit renderer** (⌘.):

```swift
/// ⌘. renders the SAME model as an NSMenu: SwiftUI cannot open a .contextMenu
/// programmatically, so the keyboard path is honest AppKit. Built fresh per press
/// (entries depend on live row state) and popped at the selected row's tracked
/// frame, falling back to a point under the header when the selected row has no
/// frame (scrolled out of the lazy list). Placement is cosmetic; routing is what
/// the tests lock.
@MainActor
enum RowMenuPresenter {
    static func popUp(
        sections: [[RowMenuEntry]],
        at rowFrame: CGRect?,
        in window: NSWindow,
        onAction: @escaping @MainActor (RowMenuAction) -> Void
    ) {
        guard !sections.isEmpty, let contentView = window.contentView else { return }
        let menu = NSMenu()
        menu.autoenablesItems = false
        for (index, section) in sections.enumerated() {
            if index > 0 { menu.addItem(.separator()) }
            for entry in section { menu.addItem(item(for: entry, onAction: onAction)) }
        }
        // SwiftUI's .global space is top-left-origin in the window's content; the
        // panel's container NSView is bottom-left-origin, so flip through its height.
        let frame = rowFrame ?? CGRect(x: 14, y: 96, width: 0, height: 18)
        let point = NSPoint(x: frame.minX + 36,
                            y: contentView.bounds.height - frame.maxY)
        menu.popUp(positioning: nil, at: point, in: contentView)
    }

    private static func item(
        for entry: RowMenuEntry,
        onAction: @escaping @MainActor (RowMenuAction) -> Void
    ) -> NSMenuItem {
        guard entry.submenu.isEmpty else {
            let parent = NSMenuItem(title: entry.title, action: nil, keyEquivalent: "")
            parent.image = NSImage(systemSymbolName: entry.systemImage, accessibilityDescription: nil)
            let sub = NSMenu()
            sub.autoenablesItems = false
            for child in entry.submenu { sub.addItem(item(for: child, onAction: onAction)) }
            parent.submenu = sub
            return parent
        }
        let item = ActionMenuItem(title: entry.title) {
            if let action = entry.action { onAction(action) }
        }
        item.image = NSImage(systemSymbolName: entry.systemImage, accessibilityDescription: nil)
        switch entry.keyHint {
        case .returnKey:
            item.keyEquivalent = "\r"
            item.keyEquivalentModifierMask = []      // default is .command; clear it
        case .optionReturn:
            item.keyEquivalent = "\r"
            item.keyEquivalentModifierMask = [.option]
        case nil:
            break
        }
        return item
    }
}

/// NSMenuItem that owns its handler (target-action over a stored closure), so the
/// presenter needs no shared mutable target table.
private final class ActionMenuItem: NSMenuItem {
    private let handler: @MainActor () -> Void

    init(title: String, handler: @escaping @MainActor () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(invoke), keyEquivalent: "")
        self.target = self
    }

    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func invoke() {
        MainActor.assumeIsolated { handler() }
    }
}
```

(NSMenu has no destructive role; the Delete item renders as a normal item in the
AppKit surface. Acceptable v1 divergence, cosmetic only.)

### Step 6: `HistoryPanelView` wiring

**6a. Attach the context menu** in `rowList`, directly after the `.onTapGesture`
modifier on `HistoryRowView` (right-click and ⌃click never fire the tap gesture, so
the paste-on-select corner is unaffected; verified in the live pass):

```swift
.contextMenu { RowContextMenuContent(row: row, viewModel: viewModel) }
```

**6b. Track the selected row's frame** for the ⌘. pop. New state + preference:

```swift
@State private var selectedRowFrame: CGRect?

private struct SelectedRowFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        value = value ?? nextValue()
    }
}
```

On the row (inside the ForEach, alongside the existing selection background):

```swift
.background(
    viewModel.selectedID == row.id
        ? GeometryReader { proxy in
            Color.clear.preference(key: SelectedRowFrameKey.self,
                                   value: proxy.frame(in: .global))
          }
        : nil
)
```

And on the outer `Group` in `body`:

```swift
.onPreferenceChange(SelectedRowFrameKey.self) { selectedRowFrame = $0 }
```

**6c. The ⌘. key.** In `installKeyMonitor`, in the UNLOCKED section (after the ⌘R
handler, before the digit handling), so the locked branch's pass-through keeps the
menu unreachable while locked:

```swift
// ⌘. opens the action menu for the selected row (the keyboard mirror of ⌃click).
if flags.contains(.command), event.charactersIgnoringModifiers == "." {
    let window = event.window
    MainActor.assumeIsolated { presentActionMenu(in: window) }
    return nil
}
```

And the presenter call:

```swift
/// Pop the ⌘. menu for the selected row. Async dispatch lets the key-monitor
/// closure return before NSMenu's tracking loop starts. Full mode only (the strip
/// is the glance surface; see Non-goals).
@MainActor private func presentActionMenu(in window: NSWindow?) {
    guard let window,
          !viewModel.isLocked,
          viewModel.displayMode == .full,
          let id = viewModel.selectedID,
          let row = viewModel.rows.first(where: { $0.id == id })
    else { return }
    let sections = RowMenuModel.sections(for: row, isLocked: viewModel.isLocked)
    let frame = selectedRowFrame
    DispatchQueue.main.async { [viewModel] in
        RowMenuPresenter.popUp(sections: sections, at: frame, in: window) { action in
            viewModel.performMenuAction(action, rowID: id)
        }
    }
}
```

### Step 7: `AppDelegate` wiring

Two new methods next to `paste(rowID:)` / `pin(rowID:)`:

```swift
/// "Copy without pasting": decrypt and place on the pasteboard with the same markers
/// as a paste (ConcealedType for secrets, source attribution, poller skip), but no
/// app activation and no synthesized ⌘V. The nil-request branch is the same
/// TTL-boundary feedback as paste (fix-03): the stale row drops, no alert, no decrypt.
private func copy(rowID: UUID) {
    guard let query = historyQuery, let pasteCoordinator else { return }
    Task { [weak self] in
        guard let request = try? await query.pasteRequest(for: rowID) else {
            await self?.refreshPanelIfNeeded()
            return
        }
        await pasteCoordinator.copyToClipboard(request)
        self?.panel?.hide()
    }
}

/// Set (interval from NOW) or clear (nil) one row's TTL, then refresh so the TTL
/// badge and the panel's expiry schedule re-derive from the new value. Metadata
/// only; no decrypt, no index work (purge forwards removals when the row later dies).
private func setTTL(rowID: UUID, interval: TimeInterval?) {
    guard let store else { return }
    Task { [weak self] in
        try? await store.setExpiry(interval.map { Date().addingTimeInterval($0) }, id: rowID)
        await self?.refreshPanelIfNeeded()
    }
}
```

The VM construction in `openPanel()` gains two arguments after `onDelete:`:

```swift
onCopy: { [weak self] id in self?.copy(rowID: id) },
onSetTTL: { [weak self] id, interval in self?.setTTL(rowID: id, interval: interval) },
```

(`urlOpener` keeps its production default; only tests inject it.)

### Step 8: doc sync

- `docs/ui-design.md` §6.4: status PLANNED → **SHIPPED (partial)**. Keep the mock,
  add one paragraph: nine entries wired (list them), five hidden pending their
  features (Add tag, Move to Secure, Edit before paste → future plans; Paste with
  transform → feature-06; Save to file → needs a plaintext-on-disk policy decision),
  and note the shortcut-hint rule (only ↩/⌥↩ shown).
- `docs/feature-implementation.md`: the §2 status row "Row action context menu (⌘.)"
  → Shipped (partial: 9 of 14 entries; `RowMenuModel` + two renderers), and the §7
  "Row action menu (#6)" paragraph updated to past tense with the hidden-entry list.

## Security invariants

- **One model, one dispatch, no drift.** Both surfaces render `RowMenuModel.sections`
  verbatim and dispatch through `performMenuAction`; visibility logic exists nowhere
  else. A future entry added to the model appears on both surfaces with the same
  gating or not at all.
- **No new decrypt surface beyond the two specified reads.** The menu's content paths
  are exactly: `pasteRequest` (paste AND copy; expiry-gated, `concealed`-flagged) and
  `fullPreview` (Open URL and Show details; expiry gate, then mask-before-decrypt).
  No new Core read, no payload access from the model or renderers (they see only
  `HistoryRow` metadata).
- **Copy of a secret = paste of a secret.** `copyRow` shares `deliverGated` with
  `requestPaste`: gate consulted for secret-shaped rows when
  `requireTouchIDForCredentials` is on, revealed rows skip the re-prompt, nil gate
  fails closed. The copied write stamps `org.nspasteboard.ConcealedType` (so other
  managers AND our own poller skip the re-placed plaintext) and
  `org.nspasteboard.source`, and reports its changeCount to the poller skip. Locked
  in by tests; `copyToClipboard` structurally cannot synthesize ⌘V.
- **Open URL cannot touch a secret and cannot fire arbitrary schemes.** Visibility
  excludes secret-shaped rows; the read fail-closes anyway (`fullPreview` masks
  before decrypt, expiry-gates before that); `openableURL` allows only http/https;
  the URL is never logged.
- **Locked means no menu, three layers deep.** No rows render under `LockView` (no
  `.contextMenu` to invoke); the ⌘. handler sits below the key monitor's locked
  branch; `sections(for:isLocked: true)` returns `[]` and `performMenuAction` guards
  `!isLocked`. The recording mask changes nothing: the menu shows no clip content,
  and every action keeps its shipped under-mask behavior (Show details renders
  through `detailDisplay`, which masks).
- **Set TTL respects the whole expiry contract by construction.** One metadata UPDATE;
  `notExpiredCondition` (filter), `purgeExpired` (deletion), pinned exemption, and
  the fix-03 panel reschedule all read `expires_at` and need no changes. From-now
  semantics mean a choice can never expire a row at apply time.
- **Never-capture writes settings, not content.** The insert flows through
  `setSettings` → `update(settings:)` (persist + fan-out), the same path the Settings
  window uses; the capture skip happens in `CaptureCoordinator.handle` BEFORE any
  content read, as today.
- **In-flight task hygiene.** `openURLTask` is cancelled by the lock wipe and on every
  panel hide, like `revealTask`/`pasteGateTask`; the shared `pasteGateTask` keeps at
  most one auth prompt in flight across paste and copy.
- **No new entitlements, no content in logs, nothing leaves the device.** The two new
  reason strings are static. `NSWorkspace.open` hands the URL to the OS; that is the
  feature, user-initiated.

## Non-goals

- **The five hidden entries.** Add tag (no tag feature), Move to Secure (no secure
  store; feature-10/11 own the storage story), Edit before paste (no editor), Paste
  with transform (feature-06 lands the engine and adds its own entry plus the ⌥⌘↩
  hint), Save to file (writing decrypted clip content to disk needs its own security
  decision: location, format, concealed handling; hiding the entry IS the decision
  for now).
- **No menu in the quick strip.** The strip is the glance-and-paste surface (ui-06);
  its cells keep click-to-paste. ⌘. no-ops in strip mode.
- **No ⌘P / ⌫ key bindings and no such hints.** ui-02 removed dead key hints; binding
  pin/delete keys is separate polish if ever requested.
- **No "reset to category default" TTL choice and no checkmark on the current TTL**
  (mapping a stored `expires_at` back to a menu choice is ambiguous; revisit with
  live feedback).
- **No select-on-right-click.** SwiftUI's `.contextMenu` has no will-show hook;
  every action carries the explicit `row.id` (the ui-03 inline-cluster pattern), so
  correctness never depends on selection. The ⌘. path acts on `selectedID` by
  definition.
- **No NSMenu destructive styling** (AppKit menus have no role; the SwiftUI surface
  shows Delete in red, the AppKit one shows it last in its own section).

## Test plan

XCTest, zero sleeps, awaitable task handles, injected seams (fix-03 style). VM tests
build on the existing `HistoryPanelViewModelTests`/`HistoryPanelLockTests` harnesses
(`makeViewModelWithStore`, `FakeAuthGate`, `insertCredentialItem`); two new spies:
an `onCopy`/`onSetTTL` recorder pair and a `urlOpener` URL recorder. Link rows are
inserted as items whose UTI list includes `public.url` plus a plain-text payload
(driving `derivePrimaryType` → `.link`).

### `RowMenuModelTests.swift` (new, UI target, 12 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testStandardTextRowSectionsAndOrder` | exact id order for a text row with a source app: [paste, paste-plain, copy] · [pin, ttl] · [never-capture, details] · [delete]; no open-url |
| 2 | `testLinkRowShowsOpenURL` | `.link` row gains the open-url section between ttl and never-capture |
| 3 | `testSecretShapedLinkRowHidesOpenURL` | a redacted `.link` row offers no open-url (visibility reads `isSecretShaped`) |
| 4 | `testCredentialRowKeepsPasteCopyDelete` | secrets are not hidden from the menu; the FUNNEL gates them (visibility != security) |
| 5 | `testPinnedRowShowsUnpin` | title/icon flip on `row.pinned` |
| 6 | `testNoBundleIDHidesNeverCapture` | a row with nil `sourceBundleID` has no never-capture entry; details remains |
| 7 | `testNeverCaptureTitlePrefersAppName` | "Never capture from “Slack”" with a name; bundle id when the name is nil |
| 8 | `testLockedReturnsEmptySections` | `isLocked: true` → `[]` (defense in depth) |
| 9 | `testTTLSubmenuChoicesAndIntervals` | five choices, intervals 3600/86 400/604 800/2 592 000/nil, stable ids |
| 10 | `testDeleteIsDestructiveAndLastSection` | role + position |
| 11 | `testUnbuiltEntriesAreAbsent` | no entry titled Add tag… / Move to Secure / Edit before paste… / Paste with transform / Save to file… (locks the hidden set; feature-06 will deliberately break this) |
| 12 | `testKeyHintsOnlyOnPasteEntries` | `.returnKey` on paste, `.optionReturn` on paste-plain, nil everywhere else (the ui-02 no-dead-hints rule) |

### `RowMenuActionTests.swift` (new, UI target, 18 cases)

Dispatch and the new actions:

| # | Test | Locks in |
|---|---|---|
| 1 | `testPerformPasteRoutesToOnPasteFullFormat` | `.paste` → `onPaste(id, false)` |
| 2 | `testPerformPastePlainRoutesAsPlainText` | `.pastePlainText` → `onPaste(id, true)` |
| 3 | `testPerformMenuActionWhileLockedNoops` | locked VM: every action fires no callback, no prompt |
| 4 | `testCopyNonSecretFiresOnCopyUnprompted` | plain row: `onCopy` hit once, zero gate prompts (today's paste parity) |
| 5 | `testCopySecretPromptsWithCopyReason` | gate true: await `pasteGateTask`; `onCopy` fired; recorded reason == "copy a stored credential" |
| 6 | `testCopySecretGateFailDoesNotCopy` | gate false: prompted once, `onCopy` never fired (fail closed) |
| 7 | `testCopyRevealedSecretSkipsSecondPrompt` | reveal (1 prompt) then copy: still 1 prompt, `onCopy` fired |
| 8 | `testCopyGateOffCopiesUnprompted` | `requireTouchIDForCredentials: false`: no prompt, `onCopy` fired |
| 9 | `testCopySecretNilGateFailsClosed` | no gate injected: nothing fires |
| 10 | `testSetTTLMapsChoiceToInterval` | `.setTTL(.oneHour)` → `onSetTTL(id, 3600)`; `.forever` → `onSetTTL(id, nil)` |
| 11 | `testNeverCaptureInsertsBundleAndPropagates` | `settings.deniedBundleIDs` contains the row's bundle AND `onSettingsChange` fired with it (persist + fan-out proof) |
| 12 | `testNeverCaptureWithoutBundleIDNoops` | nil-source row: settings untouched, no propagation |
| 13 | `testShowDetailsPaneOnSelectsAndLoadsDetail` | pane on: `selectedID` moves, await `detailTask`, `detail?.id == id`, `peekedID == nil` |
| 14 | `testShowDetailsPaneOffOpensPeekIdempotently` | pane off: peek opens with detail; a second invocation keeps it open (no toggle-close) |
| 15 | `testOpenLinkRowOpensURLAndClosesPanel` | link row "https://example.com/x": spy receives the URL, `onClose` fired |
| 16 | `testOpenLinkRowRejectsNonLinkAndSecretShapedRows` | a text row and a redacted link row: spy never called, no task |
| 17 | `testOpenableURLAllowsOnlyHTTPSchemes` | pure: `https://`/`http://` pass (trimmed); `file:///etc/passwd`, `javascript:alert(1)`, `ssh://`, and non-URL text return nil |
| 18 | `testOpenLinkRowExpiredRowNoops` | injected `now` past the row's TTL: `fullPreview` answers nil, spy never called (the expiry gate covers the menu) |

### `PasteCoordinatorTests.swift` additions (Core, 3 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testCopyToClipboardWritesFormatsAndSourceMarker` | full formats land on the injected pasteboard + `org.nspasteboard.source` set |
| 2 | `testCopyToClipboardStampsConcealedForSecret` | `concealed: true` request → `ConcealedType` present on the pasteboard (the CLAUDE.md §6 marker, same assertion shape as the paste test) |
| 3 | `testCopyToClipboardReportsChangeCountToPoller` | `onPasteboardWrite` receives the written changeCount (self-recapture skip). That `copyToClipboard` never activates an app or synthesizes ⌘V is structural (the method body contains neither) and is review-verified |

### `ClipStoreExpiryTests.swift` (new, Core, on the store+query harness, 4 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testSetExpiryFutureMovesTheBoundary` | set now+3600 on a no-TTL row: visible at `recent(now)`, hidden at `recent(now + 3601)` (the gate reads the new value) |
| 2 | `testSetExpiryNilMakesRowPermanent` | clear an expiring row's TTL: visible far past the old boundary; `purgeExpired` leaves it |
| 3 | `testSetExpiryThenPurgeDeletesCiphertext` | shortened TTL + `purgeExpired(now: past boundary)`: row AND payload rows gone (cascade), id returned for index pruning |
| 4 | `testSetExpiryOnPinnedRowStaysVisible` | pinned + past-dated `expires_at` via the API: still visible, still unpurged (pin exemption holds end to end) |

Suite count: 292 → **≈329** (12 + 18 + 3 + 4 = 37 new). The exact figure may shift a
case or two during implementation; green is the bar. Expected ripple: none in the
existing paste tests (the `deliverGated` refactor preserves `requestPaste` behavior
byte for byte, which the existing funnel tests prove for free).

### Verified by review / live pass, not unit test

- **The two renderers** are thin mappings over the tested model; review checks they
  render `sections` verbatim and dispatch every action through `performMenuAction`
  with the row's id.
- **NSMenu placement** (the coordinate flip, the fallback point) is cosmetic;
  confirmed in the live pass.
- **⌃click does not trigger the tap gesture** (so paste-on-select cannot fire from a
  right-click): SwiftUI routes secondary clicks to `.contextMenu`, confirmed live.
- **User live checklist** (per the standing preference, ask before running any
  `copynest-ui-automation` pass; the user often verifies live UI themselves):
  1. Right-click a text row: the menu shows the nine wired entries with separators;
     Paste pastes into the previously focused app.
  2. ⌘. with a row selected pops the same menu near the row; ⎋ dismisses it.
  3. Copy without pasting on a credential: Touch ID prompt, then the clipboard holds
     the secret, no ⌘V fires, and the panel's top row does NOT re-capture it
     (ConcealedType + poller skip).
  4. Open URL on a link row opens the browser and closes the panel; the entry is
     absent on non-link rows.
  5. Never capture from "X": copying in X afterward stores nothing; X appears in
     Settings → Capture's denied list.
  6. Set TTL → 1 hour shows a ~1 h badge; Keep forever clears the badge; a 60 s
     choice makes the row vanish from the open panel at the boundary (fix-03's
     reschedule reading the new value).
  7. Show details with the pane off opens the in-list peek.
  8. With the panel locked, ⌘. does nothing.

## Done-criteria checklist

Restated from `ui-07-row-action-menu.md` "Done when":

- [ ] **⌃click opens the menu.** *Verify:* `.contextMenu` renders the model
      (RowMenuModelTests 1-12 for content; live check 1 for the gesture).
- [ ] **⌘. opens the menu** for the selected row. *Verify:* the key-monitor handler +
      `RowMenuPresenter` (review) + live check 2; locked/strip/empty-selection guards
      reviewed; model emptiness while locked is test 8.
- [ ] **The wired actions work**: Paste/Paste-plain (existing funnel, routing tests
      1-2), Copy (tests 4-9 + coordinator 1-3), Pin (existing path), Set TTL (test 10
      + store 1-4), Open URL (tests 15-18), Never capture (tests 11-12), Show details
      (tests 13-14), Delete (existing path). *Verify:* `swift test` + live checks 3-7.
- [ ] **The rest are clearly pending**: the five unbuilt entries are hidden (model
      test 11) and documented as pending with their owning plans (step 8 doc sync).
- [ ] **No menu while locked** (model test 8, monitor placement, live check 8).
- [ ] **`swift build` and `swift test` green (≈329), zero warnings.**

## Risks / open questions

1. **NSMenu placement cosmetics.** The SwiftUI-global → NSView coordinate flip and
   the scrolled-out fallback point may land the ⌘. menu a few points off. Cosmetic;
   adjust from the live pass. The menu's correctness (entries, routing) never
   depends on placement.
2. **Gesture interplay.** `.contextMenu` + `.onTapGesture` + the inline buttons on
   one row: SwiftUI routes secondary clicks to the context menu and the buttons
   consume their own hits (ui-03), so no conflict is expected; the paste-on-select
   corner is the case to watch live (a ⌃click must not paste).
3. **Keep forever on a credential** retains a secret indefinitely, like pinning. It
   is an explicit per-row user action behind a deliberate submenu; parity with pin
   was the call. If review wants friction, gating the `forever` choice for
   secret-shaped rows through `deliverGated` is a three-line follow-up.
4. **The shared `pasteGateTask`** means a copy prompt cancels a pending paste prompt
   and vice versa. One auth prompt in flight is the feature-05 rule; unchanged.
5. **`keyEquivalent` on the popped NSMenu** (↩/⌥↩ display) could in principle eat a
   Return meant for the highlighted item while the menu is open; both resolve to the
   same Paste action, and the hints are display-only by decision. If the live pass
   shows oddity, drop the NSMenu key equivalents (the SwiftUI side keeps its
   `.keyboardShortcut` hints).
6. **Open URL reads the plain-text payload only.** A `.link` row with a `public.url`
   payload but no plain text no-ops silently. Typical browser copies carry both;
   decoding the `public.url` payload bytes is a small follow-up if a real case
   appears.
7. **`deliverGated` is the one funnel to protect.** Any future menu entry that
   touches row content must route through it (or through an equally gated read) and
   be flagged in review; the model's pure-visibility contract makes the review
   surface small.

---
*Generated: 2026-06-13 00:00:00*
*Based: docs/plan/ui-07-row-action-menu.md, docs/plan/PROGRESS.md (ui-03 VM-method reuse + single-writer pattern, infra-02 ConcealedType + poller-skip rules, feature-05 requestPaste funnel + isLocked/isSecretShaped + wipe list, ui-05 detail/peek seams, fix-02/fix-03 expiry machinery, ui-02 no-dead-hints rule), docs/ui-design.md §6.4, docs/feature-implementation.md §2/§7, docs/ui/ux-design.html #6, CLAUDE.md §6/§7, source at HEAD 12373c6: Sources/CopyNestUI/Panel/{HistoryRowView,HistoryPanelView,HistoryPanelViewModel,DetailPaneView,PanelWindow}.swift, Sources/CopyNestCore/{Models/Settings.swift,Storage/ClipStore.swift,Storage/HistoryQuery.swift,Security/PasteCoordinator.swift,Capture/CaptureCoordinator.swift}, Sources/CopyNestApp/AppDelegate.swift, Tests/CopyNestUITests/{HistoryPanelViewModelTests,HistoryPanelLockTests}.swift (harness patterns); format model: feature-05-lock-touchid-panic-detailed.md and feature-03-fts5-search-detailed.md*
*Prompt: Expand the ui-07 light plan into an implementation-ready plan: a pure RowMenuModel (sections of entries with visibility per row state, unit-tested as a matrix) rendered by both SwiftUI .contextMenu (⌃click/right-click) and an AppKit NSMenu popped from the key monitor (⌘.), nine entries wired (Paste/Paste-plain through the feature-05 requestPaste funnel generalized to deliverGated, Copy-without-pasting via a new PasteCoordinator.copyToClipboard that stamps ConcealedType and consults the same gate, Pin, a Set TTL submenu over a new thin ClipStore.setExpiry counted from now, Open URL for non-secret link rows via the gated fullPreview restricted to http/https, Never-capture via setSettings into deniedBundleIDs, Show details as select+peek, Delete) and five hidden (tags, secure store, edit, transform, save-to-file), locked/recording behavior pinned down, with a 37-case test plan growing the suite from 292 to ≈329.*
