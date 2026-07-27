# UI 18 · Notice rendering across surfaces: detailed implementation plan

**Track:** UI  **Order:** 34  **Status:** Done* (2026-06-27; live UI pass pending)  **Depends on:** feature-15 (the action-as-data engine, the active/snoozed/closed lifecycle, the three slices + Active-only badge, the `onLog` seam, the `.opened` transition case), ui-08 (the menu-bar badge + the `NSPopover` open seam + the right-click fallback menu), ui-12 (the two-kind notice surfaces this reworks)
**Downstream:** feature-16 (records the `.opened`/action `onLog` events ui-18 now fires), ui-19 (reuses this same `notice.actions` loop, disabling the already-taken action)
**Companion to:** `docs/plan/ui-18-notice-rendering.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (`bfa5a5e`, feature-15 done on `dev`).
It builds on the code feature-15 SHIPPED, not on the light plan's guesses. One sentence
frames the design: **every surface renders a notice the same way, by looping over
`notice.actions` (the feature-15 data) and styling each button by its `role`, plus one
fixed ✕ chrome button; the dispatch now carries the specific `UserNotice` so a per-notice
Later/✕/suppress acts on the right notice; the menu-bar badge reads the Active slice, the
menu rows + panel banner read the Listed slice, and the popover renders the Inbox slice;
and a click on a notice (menu row or banner) opens the ui-08 popover focused on it WITHOUT
changing its lifecycle state, firing a new `NoticeCenter.noteOpened` so the log records the
open.** No new `NoticeAction` cases, no per-kind UI branches, no content on any surface.

## Scope boundary (read this before touching a file)

feature-15 landed the **data and the slices**; ui-18 is the **rendering consumer**.

- **ui-18 (this plan) owns:** deleting `NoticeActionButtons`' per-kind `switch` for one
  `ForEach(notice.actions)` loop with a pure role→style map; the truncation + tooltip on
  compact surfaces; the click→popover-focused gesture and the new `NoticeCenter.noteOpened`
  that fires the (already-defined, so-far-unfired) `.opened` transition; routing each
  surface to its slice (badge = Active, menu rows + banner = Listed, popover = Inbox);
  rendering the popover Inbox with snoozed/closed styled distinctly; threading the specific
  `UserNotice` through the dispatch so Later/✕/suppress/folder-actions act per-notice; and
  the small HTML mock touch (the "Later" button).
- **feature-15 already owns (do NOT re-do):** `NoticeAction` (+ `.later`), `NoticeActionRole`,
  `NoticeActionDescriptor`, `UserNotice.actions`, the `NoticeEntry`/`NoticeLifecycleState`/
  `NoticeTransition` lifecycle, `snooze`/`dismiss`/`suppress`/`resolve`, the
  `badgeSeverity`/`listed`/`inbox`/`primaryListedNotice`/`badgeNotice` accessors, the
  `onLog` seam, and `MenuBarIconState.resolve(notice:)`. All shipped and green.
- **feature-16 owns:** the `LogStore` the `onLog` closure will feed. ui-18 only *fires more
  events* (the `.opened` and the functional `.action(...)` already wired), never imports a store.
- **ui-19 owns:** the Settings ▸ Logs Timeline. ui-18 deliberately leaves
  `NoticeActionButtons` reusable so ui-19 adds a `disabledActions` set on top of the same loop.

When in doubt whether a change belongs here, ask: "is it rendering or dispatch wiring across
the live surfaces?" If yes, it is ui-18. If it is Core model/slice/lifecycle logic, it
already shipped in feature-15.

## Overview: what exists at HEAD (the shipped feature-15 reality)

The light plan was written before feature-15 shipped. The ground truth ui-18 builds on:

- **The action data is live (`UserNotice.actions`, `UserNotice.swift:78`).** It returns the
  ordered affirmative descriptors per kind, with `.later` (role `.cancel`) appended to EVERY
  notice. `.dismiss` (the ✕) is deliberately NOT in `actions` (it is universal chrome). The
  per-kind table the loop renders:

  | Kind / detail | `actions` (in order) | roles |
  |---|---|---|
  | `oversizedImageSkipped` (advisory) | Raise limit · Disable capture · Don't show again · Later | primary · standard · destructive · cancel |
  | `clipboardCaptureFailed` `.unreadable` (permission) | Disable capture · Later | primary · cancel |
  | `clipboardCaptureFailed` `.storeWrite` (permission) | Later | cancel |
  | `watchedFolderAccessLost` (permission) | Grant Access… · Stop watching FOLDER · Turn off folder watching · Later | primary · standard · destructive · cancel |

  **Crucial fall-out:** `.suppressAdvisory` ("Don't show again", role `.destructive`) appears
  ONLY for the advisory kind. A permission kind's `actions` never contains it, so the
  data-driven loop renders no suppress affordance for a permission kind automatically; the UI
  needs no special guard (the Core `suppress` guard is defense in depth).

- **`NoticeActionRole` exists** (`NoticeAction.swift:26`): `.primary` / `.standard` /
  `.destructive` / `.cancel`. ui-18 maps these to SwiftUI button styles. No styling is in Core.

- **The lifecycle + slices are live (`NoticeCenter.swift`).** `entries: [NoticeEntry]` is the
  single store. The accessors ui-18 consumes: `badgeSeverity` (Active only, `:43`), `listed`
  (Active ∪ Snoozed, `:49`), `inbox` (`[NoticeEntry]`, all three live states, `:53`),
  `primaryListedNotice` (the interim single-notice winner, `:57`). Transitions: `snooze`,
  `dismiss` (= ✕ → closed), `suppress` (advisory-only mute), `resolve` (remove), and
  `noteAction(_:on:)` for functional actions. `post` re-arms a snoozed/closed entry to active.

- **`.opened` is defined but UNFIRED (`NoticeLifecycle.swift:36`).** The transition case
  exists; there is no method that emits it. ui-18 adds `NoticeCenter.noteOpened(_:)`. (Verified:
  `grep noteOpened Sources/` returns nothing.)

- **The badge already reads the Active slice (feature-15).** `AppDelegate.refreshMenuBarCount`
  passes `badgeSeverity: noticeCenter.badgeSeverity` into `MenuBarController.updateState`
  (`:331`), which feeds `MenuBarIconState.resolve(notice:)`. ui-18 does NOT change the badge
  source; it leaves it correct and routes the OTHER surfaces to their slices.

- **The current rendering is still single-notice (the interim ui-12 shape feature-15 kept).**
  This is what ui-18 replaces:
  - `UserNoticeView.NoticeActionButtons` (`UserNoticeView.swift:34`) is still the per-kind
    `switch`. **This is the switch ui-18 deletes.**
  - `AppDelegate.noticeObserver` (`AppDelegate.swift:167`) sets a SINGLE
    `panelVM?.notice = noticeCenter.primaryListedNotice` and calls `refreshMenuBarCount`.
  - `refreshMenuBarCount` feeds a single `notice: primaryListedNotice` into `updateState`
    (`:330`), which drives the fallback-menu row (`MenuBarController.swift:172`) and the popover
    card (`MenuBarPopoverContent.swift:34`, one `UserNoticeView`).
  - `HistoryPanelView.fullBody` (`:57`) renders one `NoticeBanner` from `viewModel.notice`.
  - `AppDelegate.handleNoticeAction(_:)` (`:355`) resolves the target via
    `primaryListedNotice` (single). With multiple notices each carrying their own Later/✕, the
    dispatch must instead carry the SPECIFIC notice. **This is the dispatch change in §5.**

- **`onNoticeAction` is `(NoticeAction) -> Void` today** on both `HistoryPanelViewModel`
  (`:63`) and `MenuBarController` (`:54`), wired in `AppDelegate` (`:299`, `:601`). ui-18
  widens it to carry the notice (§5).

## The decisions, locked

1. **One generic button view; the switch dies.** `NoticeActionButtons` becomes
   `ForEach(notice.actions) { descriptor in ... }`. The id `descriptor.id` (a `NoticeAction`)
   is both the SwiftUI identity (the descriptor is `Identifiable`) and the dispatch token. No
   surface ever branches on `kind`. Adding a future kind needs only its `actions` entry in Core
   (feature-15 already proved this headlessly); ui-18 makes it true at the view too.

2. **Role → style is a pure, unit-tested mapping; the view consumes it.** A pure
   `noticeActionStyle(for: NoticeActionRole) -> NoticeActionStyle` (a small UI enum) maps the
   data role to a visual treatment; the SwiftUI body applies the corresponding style. The
   mapping is the testable seam (the same shape `maskedDisplay → RowDisplayText` uses: a pure
   decision the view renders). The map:

   | `NoticeActionRole` | `NoticeActionStyle` | SwiftUI treatment |
   |---|---|---|
   | `.primary` | `.prominent` | `.buttonStyle(.borderedProminent)` (the default/affirmative) |
   | `.standard` | `.bordered` | `.buttonStyle(.bordered)` |
   | `.destructive` | `.destructive` | `Button(role: .destructive)` + `.buttonStyle(.bordered)` (red, heavier) |
   | `.cancel` | `.deemphasized` | `Button(role: .cancel)` + `.buttonStyle(.borderless)` (de-emphasized "Later") |

3. **The ✕ chrome stays separate from the action loop.** `NoticeDismissButton` (the ✕) stays a
   fixed control each surface renders next to the action row; it emits `.dismiss`. It is never
   in `notice.actions`, so it never appears in the `ForEach`. This keeps "Later" (a snooze in
   the action row) visibly and functionally distinct from "✕" (the close chrome).

4. **Click opens the popover focused, with no state change, via `noteOpened`.** Tapping a
   notice's BODY (not its buttons or ✕) on a menu row or the panel banner opens the ui-08
   `NSPopover` focused on that notice. Opening fires `NoticeCenter.noteOpened(notice)` →
   `.opened` (log only, NO entry/state change), so the notice stays Active, the badge stays
   lit, and it stays listed. A dedicated `onNoticeOpen` callback carries this; it is NOT a
   `NoticeAction` (the open gesture is a transition, not a button).

5. **The dispatch carries the specific notice.** `onNoticeAction` widens from
   `(NoticeAction) -> Void` to `(NoticeAction, UserNotice) -> Void`, and
   `handleNoticeAction(_:)` becomes `handleNoticeAction(_:on:)`. Each button (and the ✕) emits
   `(descriptor.id, notice)`, so Later/✕/suppress/Grant/Stop act on the notice the button
   belongs to, not on `primaryListedNotice`. `NoticeAction` itself is UNCHANGED (it stays the
   dispatch contract); only the call carries the notice alongside it. This also fixes the
   latent two-folders-lost bug in `currentFolderNotice()` (the folder actions now target the
   exact folder).

6. **Each surface reads its own slice.** Badge ← `badgeSeverity` (Active, unchanged). Menu
   rows + panel banner ← `listed` (Active ∪ Snoozed): a snoozed notice stays listed with no
   badge, a closed notice leaves. Popover ← `inbox` (`[NoticeEntry]`, so snoozed/closed render
   distinctly). The single `panelVM.notice` / `MenuBarPopoverModel.notice` fields are replaced
   by the slice arrays.

7. **Notices carry metadata only; no capture-protection needed.** A truncated label is still
   metadata (a folder display name, a byte cap), never clipboard content. No surface here shows
   content, so unlike the ui-08 last-clip popover, the notice surfaces need no
   `ScreenCapturePolicy` exclusion. (The ui-08 popover that HOSTS the inbox already excludes its
   window because it ALSO shows the last clip; the inbox adds no content to it.)

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Notifications/UserNoticeView.swift` | Delete `NoticeActionButtons`' per-kind `switch`; replace with `ForEach(notice.actions)` styled by `noticeActionStyle(for:)`, taking `compact: Bool` (truncate + `.help`) and `onAction: (NoticeAction, UserNotice) -> Void`. Add the pure `NoticeActionStyle` enum + `noticeActionStyle(for:)` map. `NoticeDismissButton` stays, now emits `(.dismiss, notice)`. `UserNoticeView` gains a `state: NoticeLifecycleState` (snoozed/closed styling: a pill + dimming) and an `onOpen` hook; `NoticeBanner` gains `compact: true`, a body-tap `onOpen`, and the widened action closure. |
| `Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift` | `MenuBarPopoverModel`: replace `notice: UserNotice?` with `inbox: [NoticeEntry]` + `focusedNoticeID: String?`. Render the Inbox: a `ScrollViewReader` over `ForEach(model.inbox)` of `UserNoticeView(entry:...)`, scrolled+highlighted to `focusedNoticeID`, snoozed/closed styled distinctly. Widen `onNoticeAction` to `(NoticeAction, UserNotice)`; add `onNoticeOpen`. |
| `Sources/CopyNestUI/MenuBar/MenuBarController.swift` | `updateState`: replace `notice:` with `listedNotices: [UserNotice]` + `inbox: [NoticeEntry]` (keep `badgeSeverity:`). Store both. `showFallbackMenu`: render one section per `listedNotices` entry (title truncated by AppKit + `.toolTip` full; selecting the title opens the popover focused → `onNoticeOpen`; a submenu/indented rows carry `notice.actions` + Dismiss). Add `func openPopover(focusing: String?)` and thread `focusedNoticeID` into the model. Widen `onNoticeAction`; add `onNoticeOpen`. |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | Replace `@Published var notice: UserNotice?` with `@Published var listedNotices: [UserNotice] = []`. Widen `onNoticeAction` to `(NoticeAction, UserNotice) -> Void`; add `var onNoticeOpen: ((UserNotice) -> Void)?`. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | `fullBody`: replace `if let notice = viewModel.notice { NoticeBanner(...) }` with `ForEach(viewModel.listedNotices) { NoticeBanner(notice: $0, compact: true, onOpen: ..., onAction: ...) }`. Wire each banner's action closure to `(action, notice)` and body-tap to `onNoticeOpen`. |
| `Sources/CopyNestCore/Notifications/NoticeCenter.swift` | Add `public func noteOpened(_ notice: UserNotice)` that calls `emit(notice, .opened)` and does NOT touch `entries` (no state change, slices unchanged). |
| `Sources/CopyNestApp/AppDelegate.swift` | `noticeObserver`: set `panelVM?.listedNotices = noticeCenter.listed` (array) + `refreshMenuBarCount`. `refreshMenuBarCount`/`updateState` call: feed `listedNotices: noticeCenter.listed`, `inbox: noticeCenter.inbox`, keep `badgeSeverity`. `handleNoticeAction(_:)` → `handleNoticeAction(_:on:)` (per-notice: `.later`→`snooze(notice)`, `.dismiss`→`dismiss(notice)`, `.suppressAdvisory`→`suppress(notice.kind)`, folder actions take the notice's folderID). Add `handleNoticeOpen(_:)` = `noteOpened` + `menuBar?.openPopover(focusing:)`. Wire `panelVM.onNoticeOpen`/`menuBar.onNoticeOpen` + the widened `onNoticeAction`. |
| `docs/ui/gallery.html` (`#notifications`) | Hand-maintained. Add the "Later" button to the advisory notice mock (the popover card foot), matching the permission card's de-emphasized Later. No new visual language. |
| `docs/ui/build-design.py` (`ntf_adv_pop`) | Add the "Later" button to the advisory card string, then re-run `python3 build-design.py` to regenerate `ux-design.html` §16. Edit the BUILDER, never the generated file. |
| `docs/ui-design.md` §16 | Flip the "Same actions everywhere, truncated" + "Click opens / Later snoozes / ✕ closes" bullets from (planned) to shipped; note the popover Inbox renders the slice. |
| `docs/feature-implementation.md` §10 | The ui-18 row → Shipped (rendering across surfaces; the log store/logs view stay feature-16/ui-19). |
| `Tests/CopyNestUITests/NoticeActionStyleTests.swift` **(new)** | The pure role→style table + the compact truncation decision. |
| `Tests/CopyNestCoreTests/NoticeCenterTests.swift` | Add `noteOpened` cases (fires one `.opened`, no state/slice change). |
| `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` | The slice→VM mapping (`listedNotices` reflects what's fed) + per-notice dispatch (snoozing B leaves A active). |
| `Tests/CopyNestUITests/MenuBarPopoverModelTests.swift` | The popover model carries the Inbox slice (active/snoozed/closed entries present with state) + the focused id. |

Untouched on purpose: the feature-15 Core types/slices/lifecycle (shipped), `MenuBarIconState`
(the badge source is already Active-only), `ScreenCapturePolicy`/`PanelWindow` (no content on
these surfaces), the capture/store/crypto layers.

## Implementation steps

### Step 1: the generic action-button view (delete the switch)

`Sources/CopyNestUI/Notifications/UserNoticeView.swift`. Replace the per-kind `switch` body of
`NoticeActionButtons` with one loop over the data, styled by a pure role map:

```swift
/// The visual treatment for an action button, mapped purely from the data role. Kept as a
/// small UI enum (not raw SwiftUI styles) so the mapping is unit-testable headlessly; the
/// view applies the corresponding style. Mirrors maskedDisplay -> RowDisplayText: a pure
/// decision the body renders.
enum NoticeActionStyle: Equatable { case prominent, bordered, destructive, deemphasized }

func noticeActionStyle(for role: NoticeActionRole) -> NoticeActionStyle {
    switch role {
    case .primary:     return .prominent
    case .standard:    return .bordered
    case .destructive: return .destructive   // "Don't show again", "Turn off folder watching"
    case .cancel:      return .deemphasized   // "Later"
    }
}

/// The affirmative action buttons for a notice, rendered generically from `notice.actions`
/// (feature-15 data). NO per-kind branch: a future kind surfaces its buttons by adding an
/// `actions` entry in Core, nothing here changes. The ✕ close is NOT here (it is the universal
/// `NoticeDismissButton` chrome). `compact` truncates labels where space is tight; the full
/// label is always the tooltip so a truncated button still reveals itself on hover.
struct NoticeActionButtons: View {
    let notice: UserNotice
    var compact: Bool = false
    let onAction: (NoticeAction, UserNotice) -> Void

    var body: some View {
        ForEach(notice.actions) { descriptor in
            actionButton(descriptor)
        }
    }

    @ViewBuilder private func actionButton(_ d: NoticeActionDescriptor) -> some View {
        let label = Text(d.title)
            .lineLimit(1)
            .truncationMode(.tail)          // never wrap; truncate the tail ("Disable Screen…")
        switch noticeActionStyle(for: d.role) {
        case .prominent:
            Button { onAction(d.id, notice) } label: { label }
                .buttonStyle(.borderedProminent)
                .help(d.title)
        case .bordered:
            Button { onAction(d.id, notice) } label: { label }
                .buttonStyle(.bordered)
                .help(d.title)
        case .destructive:
            Button(role: .destructive) { onAction(d.id, notice) } label: { label }
                .buttonStyle(.bordered)
                .help(d.title)
        case .deemphasized:
            Button(role: .cancel) { onAction(d.id, notice) } label: { label }
                .buttonStyle(.borderless)
                .help(d.title)
        }
    }
}
```

Notes the implementer should not re-litigate:
- The dispatch is `onAction(descriptor.id, notice)`: the id is the `NoticeAction` the existing
  `handleNoticeAction` path consumes, now paired with the notice (§5). No new `NoticeAction` case.
- `.help(d.title)` is set on EVERY button (harmless when not truncated, load-bearing when it is).
  This is the tooltip the light plan asks for.
- The ✕ chrome (`NoticeDismissButton`) is unchanged except its closure widens to
  `onAction(.dismiss, notice)`. It is rendered separately by the card/banner/inbox, never in
  the loop.

### Step 2: truncation + tooltip (compact vs full)

Two surface densities, one decision:
- **Full (popover card / inbox entry):** `compact: false`. Labels render in full; truncation is
  inert (the popover is 300pt wide).
- **Compact (panel banner, the slim horizontal bar):** `compact: true`. The buttons sit side by
  side, so a long label (`Stop watching ScreenshotsArchive2024`) truncates with
  `.lineLimit(1)` + `.truncationMode(.tail)` and the full label is the `.help` tooltip. A button
  is NEVER dropped or wrapped, only truncated.

How a SwiftUI surface decides it is compact: the surface passes `compact:` explicitly
(`NoticeBanner` → `true`, `UserNoticeView` → `false`). To keep the decision testable, expose it
as data on a tiny enum the view reads:

```swift
/// Which density a surface renders notices at. `truncatesLabels` is the testable truncation
/// decision (compact surfaces truncate; the popover shows full labels).
enum NoticeSurfaceDensity: Equatable {
    case popover   // full labels
    case compact   // truncate + tooltip
    var truncatesLabels: Bool { self == .compact }
}
```

`NoticeActionButtons` takes `compact: density.truncatesLabels`. The pure
`NoticeSurfaceDensity.truncatesLabels` is unit-tested (`.compact → true`, `.popover → false`);
the view modifier itself is review/live-verified (the actual on-screen truncation + hover
tooltip is the user live check).

**The AppKit fallback menu** (`MenuBarController.showFallbackMenu`) renders each action as its
own `ClosureMenuItem` ROW (one per `notice.actions` descriptor + a Dismiss), so nothing is
dropped or wrapped there either; a too-long menu title auto-truncates and we set `item.toolTip
= descriptor.title` for the full text. (A submenu per notice is the alternative if the flat
list reads long; flat is the v1 default since there is usually 0-1 notice.)

### Step 3: click → popover focused, no auto-dismiss (`noteOpened`)

**Core: the new emitter.** `Sources/CopyNestCore/Notifications/NoticeCenter.swift`, next to
`noteAction`:

```swift
/// A surface opened the popover focused on this notice (ui-18's click→popover). Logs the open
/// (`.opened`) and otherwise does NOTHING: no state change, no removal, so the notice stays
/// Active, the badge stays lit, and it stays listed. Opening is not a dismissal.
public func noteOpened(_ notice: UserNotice) {
    emit(notice, .opened)
}
```

(`.opened` is the feature-15 case that was defined but never fired; this is the only thing that
fires it. feature-16 records it.)

**UI: the open gesture.** A notice's BODY (the title/message region, not its buttons or ✕) is the
tap target. `UserNoticeView` and `NoticeBanner` gain an `onOpen: (() -> Void)?`; the body region
gets `.onTapGesture { onOpen?() }` (the action buttons and ✕ consume their own hits first, so a
button press never reads as an open). A nil `onOpen` (the inbox entries, already inside the
popover) makes the body inert.

**App: the wiring.** `Sources/CopyNestApp/AppDelegate.swift`:

```swift
/// A click on a notice (menu row or panel banner) opens the popover focused on it WITHOUT
/// changing its state (the badge stays lit, it stays listed). Logs the open via noteOpened.
private func handleNoticeOpen(_ notice: UserNotice) {
    noticeCenter?.noteOpened(notice)            // fires .opened, no state change
    menuBar?.openPopover(focusing: notice.id)   // ui-08 popover, scrolled+highlighted to it
}
```

`MenuBarController.openPopover(focusing:)` sets `popoverModel.focusedNoticeID` then shows (or, if
already shown, refreshes the content controller). The popover content uses a `ScrollViewReader`
to `scrollTo(focusedNoticeID)` on appear and draws a brief highlight ring on that entry. Wired:
`panelVM.onNoticeOpen = { [weak self] in self?.handleNoticeOpen($0) }` and
`menuBar.onNoticeOpen = { [weak self] in self?.handleNoticeOpen($0) }`.

This REVISES the earlier ui-12 "remove on open": opening is now purely additive (a log event + a
focused popover), never a lifecycle move. Only Later/✕/suppress/resolve change state.

### Step 4: surfaces consume the right slice

**The fan-out observer** (`AppDelegate.swift:167`) feeds each surface its slice instead of one
notice:

```swift
noticeObserver = noticeCenter.$entries
    .receive(on: RunLoop.main)
    .sink { [weak self] _ in
        guard let self else { return }
        self.panelVM?.listedNotices = self.noticeCenter?.listed ?? []   // Active ∪ Snoozed
        self.refreshMenuBarCount()                                       // feeds badge + listed + inbox
    }
```

**`refreshMenuBarCount` → `updateState`** drops the single `notice:` for the slice arrays
(keeping `badgeSeverity:` exactly as feature-15 left it):

```swift
self.menuBar?.updateState(
    itemCount: count, paused: self.paused, syncStatus: ...,
    isLocked: ..., lastClip: last, isMaskedForRecording: ...,
    cloudStatusText: ..., updateAvailable: self.hasUnseenUpdateNotes,
    listedNotices: self.noticeCenter?.listed ?? [],   // fallback-menu rows
    inbox: self.noticeCenter?.inbox ?? [],            // popover Inbox
    badgeSeverity: self.noticeCenter?.badgeSeverity   // icon badge (Active-only, unchanged)
)
```

**`MenuBarController`** stores `listedNotices` + `inbox`, builds the `MenuBarPopoverModel` with
`inbox` (replacing `notice`), and `showFallbackMenu` loops `listedNotices`. The badge keeps
reading `badgeSeverity` via `currentIconState()` (no change).

**`HistoryPanelView.fullBody`** renders a banner per listed notice:

```swift
ForEach(viewModel.listedNotices) { notice in
    NoticeBanner(notice: notice, compact: true,
                 onOpen: { [weak viewModel] in viewModel?.onNoticeOpen?(notice) },
                 onAction: { [weak viewModel] action, n in viewModel?.onNoticeAction?(action, n) })
}
```

Result: a snoozed notice has no badge (Active-only) but still banners and still appears in the
menu (Listed); a closed notice leaves the banner + menu but remains in the popover Inbox;
resolving removes it everywhere.

### Step 5: Later vs ✕ vs Don't-show-again (per-notice dispatch)

The three gestures are already three transitions in Core; ui-18 makes them act on the SPECIFIC
notice and renders only the affordances the data carries.

**Widen the dispatch.** `onNoticeAction: (NoticeAction, UserNotice) -> Void` on both
`HistoryPanelViewModel` and `MenuBarController`; `handleNoticeAction(_ action:on notice:)`:

```swift
private func handleNoticeAction(_ action: NoticeAction, on notice: UserNotice) {
    guard let noticeCenter else { return }
    switch action {
    case .raiseLimit:
        noticeCenter.noteAction(.raiseLimit, on: notice)
        openSettings()                                   // the cap lives in Settings ▸ Capture
    case .disableCapture:
        noticeCenter.disableClipboardImageCapture()      // clears the oversize/failure notices
    case .suppressAdvisory:
        noticeCenter.suppress(notice.kind)               // advisory-only; the guard rejects a permission kind
    case .later:
        noticeCenter.snooze(notice)                      // badge clears, stays listed + in inbox
    case .dismiss:
        noticeCenter.dismiss(notice)                     // ✕: leaves listed, stays in inbox
    case .grantFolderAccess:
        Task { await grantWatchedFolderAccess(notice) }
    case .stopWatchingFolder:
        stopWatchingFolderFromNotice(notice)
    case .disableFolderWatching:
        noticeCenter.disableFolderWatching()
    }
}
```

The folder helpers take the notice (read its `folderID` from `notice.detail`) instead of
`currentFolderNotice()`'s "last listed folder notice" lookup, so with two folders lost, each
banner's Grant/Stop acts on its own folder. (`currentFolderNotice()` is removed or kept only as a
nil-safety fallback.)

**The three gestures, distinct and routed:**

| Gesture | Surface control | `NoticeAction` | Transition | Effect |
|---|---|---|---|---|
| **Later** | a button IN the action row (role `.cancel`, de-emphasized) | `.later` | `snooze` | badge clears; STAYS in menu + banner + inbox; re-flags on the next trigger |
| **✕** | the fixed chrome button (`NoticeDismissButton`) | `.dismiss` | `dismiss` | leaves menu + banner; STAYS in the popover inbox this session; re-flags on the next trigger |
| **Don't show again** | a button in the action row (role `.destructive`, heavier/red), **advisory only** | `.suppressAdvisory` | `suppress` | permanent advisory mute; removes every entry of the kind |

**The permission-kind guarantee, two layers.** A permission notice's `actions` never contains
`.suppressAdvisory` (the data), so the loop renders NO suppress button for it; the user cannot
mute a permission kind from any surface (only its badge clears via Later). The Core `suppress`
guard (rejects non-`isSuppressible` kinds) is the second layer. ui-18 adds no UI-side `if` for
this; it falls out of the data. A test asserts a permission notice's rendered action ids contain
no `.suppressAdvisory`.

### Step 6: the popover Inbox

`MenuBarPopoverContent` renders the Inbox slice (`[NoticeEntry]` = Active ∪ Snoozed ∪
Closed-this-session). This is the session home where a clicked/snoozed/closed notice persists.

```swift
struct MenuBarPopoverModel: Equatable {
    var lastClip: HistoryRow?
    // … existing ui-08 fields …
    var inbox: [NoticeEntry] = []          // replaces the single `notice`
    var focusedNoticeID: String? = nil     // the click→popover scroll/highlight target
}
```

Render:

```swift
if !model.inbox.isEmpty {
    ScrollViewReader { proxy in
        VStack(spacing: 8) {
            ForEach(model.inbox) { entry in
                UserNoticeView(
                    notice: entry.notice,
                    state: entry.state,                 // active full; snoozed/closed dimmed + pill
                    compact: false,
                    onAction: onNoticeAction,
                    onDismiss: { onNoticeAction(.dismiss, entry.notice) }
                )
                .id(entry.id)
                .opacity(entry.state == .active ? 1.0 : 0.6)   // snoozed/closed visually distinct
            }
        }
        .onAppear { if let id = model.focusedNoticeID { proxy.scrollTo(id, anchor: .center) } }
    }
    Divider()
}
```

`UserNoticeView` gains `state: NoticeLifecycleState` (default `.active`): it shows the full card
for active, and for snoozed/closed a small "Snoozed"/"Closed" pill plus the dimming above. Each
entry renders the full action set (the loop) + the ✕ regardless of state, so a closed notice can
still be acted on from the inbox (Later re-snoozes, an action resolves it). `onOpen` is nil for
inbox entries (the popover is already open), so the body tap is inert there.

### Step 7: the HTML mock touch (the "Later" button)

The light plan calls for adding the "Later" button to the §16 notice mock; it follows the
existing action-button pattern (the permission card already has a de-emphasized `Later`), no new
visual language.

- **`docs/ui/gallery.html` (`#notifications`, hand-maintained).** In the advisory popover card
  foot (currently `Don't show this again` + `Got it`), reflect the data-driven set: keep the
  affirmative buttons and add a de-emphasized **Later** matching the permission card's
  `btn plain sm`. Minimal, faithful change; edit `gallery.html` directly (its `build-single.py`
  is broken, per the build-pipeline note).
- **`docs/ui/build-design.py` (the `ntf_adv_pop` string).** Add the same `Later` button to the
  advisory card string, then regenerate: `python3 build-design.py` → `ux-design.html`. Edit the
  BUILDER source, never the generated `ux-design.html` (Drive churns it; the builder is the
  source of truth). The permission card (`ntf_perm_pop`) already shows Later, so no change there.

## Security invariants (stated explicitly)

- **Notices carry metadata only; truncated labels are metadata.** A label is a folder display
  name or a byte cap (both already in `UserNotice.detail`), never clipboard content. Truncating
  it changes only how much of the metadata shows; the tooltip reveals the same metadata. No
  surface here renders content, so none needs screen-capture exclusion. (CLAUDE.md §6.)
- **A permission kind can never be muted from any surface.** The suppress affordance is absent
  from a permission notice's `actions` (data), so no surface renders it; the Core `suppress`
  guard rejects it regardless. Later (`snooze`) and ✕ (`dismiss`) clear only the badge / the
  list, never the kind; neither writes `suppressedNotices`. Release-blocker invariant, unchanged
  from feature-15, re-pinned by the no-suppress-button test.
- **`snooze`/`dismiss` stay distinct from `suppress`.** The data-driven loop renders Later
  (snooze) as a `.cancel`-role button and "Don't show again" (suppress) as a `.destructive`-role
  button; the ✕ (dismiss) is separate chrome. The three never collapse into one control, so a
  compact surface can clear a permission notice's badge (Later) without ever offering a mute.
- **`NoticeAction` stays the dispatch contract; no per-kind branches.** The switch is deleted in
  favor of `ForEach(notice.actions)`; the dispatch widens to carry the notice but adds no new
  `NoticeAction` case and no kind-specific view code. Core stays UI-free; `noteOpened` only
  emits a metadata-only `.opened` event through the existing `onLog` seam.
- **Opening never changes state.** `noteOpened` logs `.opened` and touches no entry, so a click
  cannot dismiss, snooze, or resolve a notice; the badge and the list are unchanged by viewing.

## Non-goals

- **No log store, no Logs view.** ui-18 only FIRES the `.opened` (and the already-wired
  `.action(...)`) events; persisting them is feature-16, and the Settings ▸ Logs Timeline is
  ui-19. ui-18 leaves `NoticeActionButtons` reusable so ui-19 adds a `disabledActions: Set<
  NoticeAction>` (dim/disable the already-taken action) on top of the same loop, no rework.
- **No new notice kind, no new `NoticeAction`.** The point is that a future kind needs only an
  `actions` entry in Core; ui-18 adds no kind and no action case.
- **No per-notice screen-capture exclusion.** Metadata-only surfaces; see the invariants.
- **No change to the badge source.** feature-15 already made it Active-only; ui-18 leaves it.
- **No live automation by default.** The headless surfaces are unit-covered; the visual/live
  checks are handed to the user (the standing preference: ask before driving the live UI).

## Test plan

XCTest, the existing harnesses, zero sleeps. The pure mappings + the slice→VM plumbing + the
`noteOpened` emit are headless; the on-screen truncation, the hover tooltip, the badge clearing
live, and the click-focuses-the-popover are the user live pass.

### `NoticeActionStyleTests.swift` (new, UI target, ~6 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testPrimaryMapsToProminent` | `noticeActionStyle(for: .primary) == .prominent` |
| 2 | `testStandardMapsToBordered` | `.standard → .bordered` |
| 3 | `testDestructiveMapsToDestructive` | `.destructive → .destructive` (the heavier/red treatment) |
| 4 | `testCancelMapsToDeemphasized` | `.cancel → .deemphasized` (Later) |
| 5 | `testCompactDensityTruncates` | `NoticeSurfaceDensity.compact.truncatesLabels == true`, `.popover == false` |
| 6 | `testEveryActionRoleHasAStyle` | iterate the four roles → each maps to a distinct style (no role unstyled) |

### `NoticeActionsTests.swift` (Core, add ~2 to feature-15's file)

| # | Test | Locks in |
|---|---|---|
| 7 | `testPermissionKindRendersNoSuppressButton` | for every permission kind, `actions.map(\.id)` does NOT contain `.suppressAdvisory` (the no-mute-affordance guarantee at the data the UI loops over) |
| 8 | `testEveryActionDescriptorHasARenderableRole` | every descriptor across all kinds has a role `noticeActionStyle` maps (defends the loop against a future role with no style) |

### `NoticeCenterTests.swift` (Core, add ~2)

| # | Test | Locks in |
|---|---|---|
| 9 | `testNoteOpenedEmitsOpenedWithoutStateChange` | spy; post a notice; `noteOpened(notice)` → exactly one `.opened` event; `entries`, the entry's `state`, `badgeSeverity`, `listed`, and `inbox` are all unchanged (opening is not a dismissal) |
| 10 | `testNoteOpenedOnSnoozedKeepsSnoozed` | post → snooze → `noteOpened` → state still `.snoozed`, `badgeSeverity` still nil, one `.opened` event |

### `HistoryPanelViewModelTests.swift` (UI, add ~2)

| # | Test | Locks in |
|---|---|---|
| 11 | `testListedNoticesReflectsTheFedSlice` | set `vm.listedNotices = [a, b]`; the VM exposes both (the slice→surface mapping at the VM seam, the way `notice` was tested in ui-12) |
| 12 | `testPerNoticeActionDispatchesTheClickedNotice` | wire `onNoticeAction` to a spy; emit `(.later, b)`; the spy records `(.later, b)`, never `a` (the per-notice dispatch carries identity, not `primaryListedNotice`) |

### `MenuBarPopoverModelTests.swift` (UI, add ~2)

| # | Test | Locks in |
|---|---|---|
| 13 | `testPopoverModelCarriesInboxSlice` | a model built from `[active, snoozed, closed]` entries exposes all three with their states (active/snoozed/closed render distinctly) |
| 14 | `testPopoverModelCarriesFocusedID` | `focusedNoticeID` set from a click is carried into the model so the inbox can scroll/highlight it |

Suite baseline ≈590 (HEAD, feature-15 done); this adds ~14 cases → **≈604**. Green is the bar;
the exact figure may shift a case or two. Expected ripple: the `onNoticeAction` signature widens
and `panelVM.notice` → `listedNotices`, so the ui-12 view-model notice test and any
`MenuBarPopoverModel(notice:)` construction in the existing `MenuBarPopoverModelTests` update to
the array/inbox shape; the `updateState` call has one caller (`AppDelegate`), updated here.

### Verified by review / handed to the user (not unit)

- **The on-screen truncation + hover tooltip** (a long "Stop watching FOLDER" label truncates in
  the banner and reveals the full text on hover). The decision is unit-tested; the rendered
  `.lineLimit`/`.truncationMode`/`.help` is review + live.
- **The badge clearing on Later but the notice staying listed** (Later → no icon badge, still in
  the menu + banner + inbox; ✕ → leaves the menu + banner, stays in the inbox; retrigger →
  badge re-lights). The slice logic is unit-tested in Core; the live menu-bar behavior is the
  user pass.
- **Click → popover focused** (clicking a banner/menu row opens the popover scrolled+highlighted
  to that notice, with no state change). `noteOpened` is unit-tested; the scroll/highlight is
  review + live.
- **The data-driven loop renders the right buttons per kind**, full in the popover, truncated in
  the banner, never dropped/wrapped; the ✕ stays the close.

## UI-verification note

This loop runs **no live automation** (the standing preference: for UI plans, ask before the
`copynest-ui-automation` live pass; the user often verifies the UI themselves). Hand the visual
notice rendering to the user; the slice logic, the role→style map, the truncation decision, the
`noteOpened` emit, and the per-notice dispatch are unit-covered above.

**User live checklist:**

1. Trigger an advisory (copy an over-cap image): the icon shows the amber badge; left-click →
   the popover Inbox shows the card with Raise limit · Disable capture · Don't show again · Later
   (full labels) and the ✕.
2. Open the history panel (⌥⌘V): the same notice banners at the top with the same action set,
   truncated where the bar is tight; hover a truncated button → the full label tooltip.
3. Click **Later**: the icon badge clears, but the notice stays in the panel banner and the menu;
   reopen the popover → it is still in the Inbox, styled as Snoozed.
4. Click **✕** on the banner: it leaves the banner and the menu; the popover Inbox still lists it
   (styled Closed). Trigger the same condition again → it re-flags Active and the badge re-lights.
5. Trigger a permission notice (folder access lost): its card/banner has Grant Access… · Stop
   watching FOLDER · Turn off folder watching · Later and the ✕ — and **no "Don't show again"**.
   Later clears its badge but it stays listed (never muted).
6. Click a notice's body in the menu row or the banner: the popover opens scrolled+highlighted to
   that notice, and the notice does NOT disappear from the menu/banner/badge (opening ≠ dismiss).
7. Right-click the icon: the fallback menu lists each listed notice (title truncated + tooltip)
   with its actions reachable.

## Done-criteria checklist

Restated from `ui-18-notice-rendering.md` "Done when", each made checkable:

- [ ] **The same action set renders in the popover (full labels), menu rows, and history rows
      (truncated + tooltip), never dropped or wrapped; "Later" is on every notice, ✕ stays the
      close.** *Verify:* `NoticeActionStyleTests` 1-6 (role→style + truncation decision),
      `NoticeActionsTests` 7-8 (the data the loop renders); user checks 1-2, 5, 7.
- [ ] **Clicking a notice opens the popover focused on it WITHOUT removing it from the menu,
      history, or badge; only Later/✕/suppress/resolve change state.** *Verify:*
      `NoticeCenterTests` 9-10 (`noteOpened` no-state-change); user check 6.
- [ ] **"Later" clears the badge but keeps the notice in the menu and history; ✕ removes it from
      both; both re-flag (badge re-lit) on retrigger.** *Verify:* the feature-15 lifecycle tests
      (shipped green) + `MenuBarPopoverModelTests` 13 (inbox styling) + the per-notice dispatch
      test 12; user checks 3-4.
- [ ] **"Don't show again" suppresses advisory kinds only and is absent for permission kinds.**
      *Verify:* `NoticeActionsTests` 7 (no suppress descriptor on a permission kind) + the
      feature-15 suppress-guard test (shipped green); user check 5.
- [ ] **Each surface reads its slice: badge = Active, menu/banner = Listed, popover = Inbox.**
      *Verify:* `HistoryPanelViewModelTests` 11 (`listedNotices`) + `MenuBarPopoverModelTests`
      13-14; review of the `noticeObserver`/`updateState` slice feed.
- [ ] **`NoticeAction` stays the dispatch contract; the per-kind switch is gone; no per-notice
      screen-capture exclusion added.** *Verify:* review of the diff (the `ForEach` loop, the
      widened-but-same-cases dispatch, no `ScreenCapturePolicy` change here).
- [ ] **The HTML mock shows the "Later" button** (gallery.html + regenerated ux-design.html).
      *Verify:* review; re-run `build-design.py`.
- [ ] **`swift build` and `swift test` green (≈604), zero warnings.** The live UI pass (badge →
      click → popover focus → Later clears badge but stays listed → ✕ removes from list →
      retrigger re-lights badge → no mute on permission) is handed to the user.

## Risks / open questions

1. **Clicking the panel banner opens the menu-bar popover.** The banner lives in the panel
   window; opening an `NSPopover` anchored to the status item from there works but is a slightly
   unusual cross-window move. It satisfies req-1 and fires `.opened`. If the live pass finds it
   jarring, the fallback is to make the banner's body-tap a no-op (the banner already carries the
   full inline actions) and keep click→popover for the menu row only; the `noteOpened` emit and
   the test stay either way. Decided default: wire both, per the light plan.
2. **The fallback menu with multiple notices.** Flat rows (one section per listed notice) can get
   long if several notices are listed at once (rare). If it reads long in the live pass, switch
   each notice to a submenu carrying its actions; the data and dispatch are identical, only the
   `NSMenu` shape changes.
3. **`primaryListedNotice` after the per-notice dispatch.** It becomes unused by the surfaces
   (each reads its slice) and by the dispatch (each button carries its notice). Keep it (it is
   public and harmless, and the folder-action nil-fallback may still want it) or delete it with
   its one Core test; low-risk either way. The plan keeps it to minimize churn.
4. **The widened `onNoticeAction` / `updateState` signatures.** One call site each
   (`AppDelegate`), updated here; the existing `MenuBarPopoverModelTests` that build a model with
   `notice:` move to `inbox:`. No other caller exists, so the widening breaks nothing silently.
5. **Inbox growth in a long session.** Closed notices accumulate in `entries` until resolved or
   the session ends (they are session-transient, never persisted). Acceptable for v1; a
   "Clear inbox" affordance is a ui-19/follow-up concern, not ui-18.

---
*Generated: 2026-06-27*
*Based: docs/plan/ui-18-notice-rendering.md (the light plan's 5 steps + done-criteria), docs/plan/feature-15-notice-engine-detailed.md + the SHIPPED feature-15 code (Sources/CopyNestCore/Notifications/{NoticeAction,UserNotice,NoticeLifecycle,NoticeCenter,NoticeDecision}.swift), the surfaces ui-18 reworks (Sources/CopyNestUI/Notifications/UserNoticeView.swift, Sources/CopyNestUI/MenuBar/{MenuBarController,MenuBarIconState,MenuBarPopoverContent}.swift, Sources/CopyNestUI/Panel/{HistoryPanelView,HistoryPanelViewModel}.swift, Sources/CopyNestApp/AppDelegate.swift), docs/plan/PROGRESS.md (ui-08 + ui-12 + feature-15 entries: the `.opened` defined-but-unfired note, the slice consumers staged for ui-18, badgeNotice(for:) public-but-unused), docs/ui-design.md §16, docs/ui/gallery.html #notifications + docs/ui/build-design.py (ntf_adv_pop), CLAUDE.md §6, format model docs/plan/ui-08-menubar-icon-popover-detailed.md + ui-05-preview-pane-peek-detailed.md*
*Prompt: Expand the ui-18 light plan into an implementation-ready plan against the SHIPPED feature-15 engine: the generic ForEach(notice.actions) button view with a pure role→style map (.primary→prominent / .standard→bordered / .destructive→destructive / .cancel→deemphasized) and the ✕ chrome kept separate; truncation + tooltip on compact surfaces (.lineLimit(1)+.truncationMode(.tail)+.help, density decision); click→popover focused with no state change via a new NoticeCenter.noteOpened firing the unfired .opened transition; each surface reading its slice (badge=Active, menu rows+banner=Listed, popover=Inbox) with the per-notice dispatch widening onNoticeAction to (NoticeAction, UserNotice); the popover Inbox rendering active/snoozed/closed distinctly; the HTML mock Later-button touch (gallery.html hand-edit + build-design.py regen); and the headless-vs-live test split (role→style, truncation decision, slice→VM mapping, noteOpened emit, no-suppress-for-permission headless; badge/click/tooltip live).*
