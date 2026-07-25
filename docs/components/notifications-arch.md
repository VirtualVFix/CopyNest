# Notifications (notice engine)
#copynest/notifications #arch

**Section Label**:

> [[design]]: architecture, security, storage, and platform targeting (the §6 notice bullet)
> [[ui-design]]: UI spec (§16 covers the notice surfaces)
> [[feature-15-notice-engine-detailed]]: the engine plan (actions-as-data, lifecycle, slices)
> [[ui-18-notice-rendering-detailed]]: the cross-surface rendering plan this layer lands
> [[settings-arch]]: the `SettingsFallbackReport` -> `SettingsResetNotice.mapping` -> this engine's `post` seam that posts the fix-17 `settingsReset` advisory
> [[capture-arch]]: the fix-19 oversized-sibling policy that posts the `oversizedTextSkipped` kind below
> [[storage-arch]]: `HistoryQuery.setFailureSink` feeds the fix-21 `decryptFailure` kind below
> [[security-arch]]: `MasterKeyLoadReport.provenance` + `secureEnclaveFallbackNoticeShouldPost` drive the fix-21 `secureEnclaveFallback` kind below
> [[README]]: components index

The notice engine is the Core subsystem that decides what to tell the user when CopyNest
skips a capture, hits a capture failure, or loses access to a watched folder. It holds the
live notices, a per-notice presentation lifecycle, and the data that surfaces render, and
it does all of this without importing AppKit, SwiftUI, the settings store, or the log
store. Every notice carries metadata only (a byte cap, a source-app display name, a folder
display name), never clipboard content, by construction: `UserNotice` has no content field.

feature-15 rebuilt the ui-12 / extra-04 core into a generic engine: each `NoticeKind`
declares its action buttons as data, and each live notice runs a four-state lifecycle
(Active / Snoozed / Closed / Resolved) the surfaces slice. ui-18 then shipped the
cross-surface rendering: every surface renders a notice the same way (one loop over
`notice.actions`), each surface reads its own slice, and a click opens the popover focused
on the notice without changing its state. This doc covers the engine and the model first,
then the ui-18 rendering layer.

## Links
- [nspasteboard.org conventions](https://nspasteboard.org/)

**Internal**:

- Sources/CopyNestCore/Notifications/NoticeAction.swift
- Sources/CopyNestCore/Notifications/UserNotice.swift
- Sources/CopyNestCore/Notifications/NoticeLifecycle.swift
- Sources/CopyNestCore/Notifications/NoticeDecision.swift
- Sources/CopyNestCore/Notifications/NoticeCenter.swift
- Sources/CopyNestUI/Notifications/UserNoticeView.swift
- Sources/CopyNestUI/MenuBar/MenuBarController.swift
- Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift
- Sources/CopyNestUI/Panel/HistoryPanelView.swift
- Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift
- Sources/CopyNestApp/AppDelegate.swift
- Sources/CopyNestCore/Security/MasterKeyStore.swift (`secureEnclaveFallbackNoticeShouldPost`)
- Sources/CopyNestCore/Logging/LogStore.swift (the two new kinds' log rendering)
- Tests/CopyNestCoreTests/NoticeActionsTests.swift
- Tests/CopyNestCoreTests/NoticeCenterTests.swift
- Tests/CopyNestCoreTests/NoticeDecisionTests.swift
- Tests/CopyNestCoreTests/DecryptFailureNoticeTests.swift
- Tests/CopyNestCoreTests/MasterKeyReportingTests.swift (the release-vs-DEBUG post decision)
- Tests/CopyNestUITests/NoticeActionStyleTests.swift
- Tests/CopyNestUITests/MenuBarPopoverModelTests.swift
- Tests/CopyNestUITests/HistoryPanelViewModelTests.swift
- Tests/CopyNestUITests/UnreadableRowDisplayTests.swift (`testNewKindsHaveIcons`, `testHistoricalThreadReconstructsForNewKinds`)
- docs/plan/fix-21-decrypt-failure-surfacing-detailed.md (section C, the two new kinds and the `isSuppressible` override)

## Architecture
The capture pipeline and the screenshot watcher post notices into the center. The center
keeps one ordered, id-deduped store of `NoticeEntry`; the pure `NoticeDecision` cuts that
store into the slices each surface reads, and the badge reads the Active slice alone. Every
post and transition also fires the metadata-only `onLog` event the log store (feature-16)
will consume.

```mermaid
flowchart TD
    subgraph Triggers["Trigger sources (CopyNestCore/Capture)"]
        direction TB
        T1[CaptureCoordinator onSkip / onFailure]
        T2[ScreenshotWatcher onNotice / onResolveNotice]
        T1 ~~~ T2
    end

    Triggers --> Center[NoticeCenter.post]
    Center --> Entries[(entries: array of NoticeEntry)]
    Entries --> Decision[NoticeDecision slices]

    subgraph Slices["Slices (pure functions of entries + state)"]
        direction TB
        A[active -> menu-bar badge]
        L[listed = active + snoozed -> menu row / panel banner]
        I[inbox = all live -> popover]
        A ~~~ L ~~~ I
    end

    Decision --> Slices
    Slices --> Surfaces[Menu bar badge / menu row / panel banner / popover card]
    Center --> Log[onLog: NoticeLogEvent -> feature-16]
```

## Types
The whole engine is Foundation-only. `NoticeAction` moved from the UI into Core in
feature-15 so `UserNotice.actions` can be computed in Core; the UI now references it through
`import CopyNestCore`.

| Type | File | Role |
|------|------|------|
| `NoticeSeverity` | `UserNotice.swift` | `.advisory` (mutable) or `.permission` (never mutable). |
| `NoticeKind` | `UserNotice.swift` | The closed kind set, string-raw for back-compat: `oversizedImageSkipped`, `clipboardCaptureFailed`, `watchedFolderAccessLost`, plus the two ui-15 permission kinds, fix-17's `settingsReset` (advisory), fix-19's `oversizedTextSkipped` (advisory), and fix-21's `decryptFailure` (advisory) + `secureEnclaveFallback` (advisory severity, non-suppressible) -- see [[settings-arch]], [[capture-arch]], [[storage-arch]], [[security-arch]]. `severity` derives from `kind`; `isSuppressible` is now a per-kind table (`severity == .advisory && self != .secureEnclaveFallback`), not a pure severity derivation, so a standing security downgrade can be advisory-SEVERITY (it must not outrank a real permission notice on the badge) while staying impossible to mute. `coalescesCount` (fix-21) marks the kinds whose repeated posts merge `count` rather than replace in place: `{oversizedImageSkipped, decryptFailure}`. New kinds append LAST (raw-value stability). |
| `CaptureFailureReason` | `UserNotice.swift` | Content-free cause token (`storeWrite` / `unreadable`); keeps system error strings (which can embed SQL + args) out of a notice. |
| `UserNotice` | `UserNotice.swift` | The metadata-only value: `kind`, `Detail`, coalescing `count`, computed `id` / `title` / `message` / `actions`. No content field. |
| `NoticeAction` | `NoticeAction.swift` | The stable dispatch contract a surface emits; `Sendable, Hashable`. feature-15 added `.later`. |
| `NoticeActionRole` | `NoticeAction.swift` | Style hint as data (`primary` / `standard` / `destructive` / `cancel`); the UI maps it to a button style. |
| `NoticeActionDescriptor` | `NoticeAction.swift` | One button as data: dispatch `id` + metadata-only `title` + `role`. Never a closure. |
| `NoticeLifecycleState` | `NoticeLifecycle.swift` | A live entry's state: `active` / `snoozed` / `closed`. Resolved is not here (it removes the entry). |
| `NoticeEntry` | `NoticeLifecycle.swift` | A `UserNotice` + its state; `id` forwards to the notice id. The center stores an array of these. |
| `NoticeTransition` | `NoticeLifecycle.swift` | What happened: `posted` / `reTriggered` / `opened` / `snoozed` / `closed` / `suppressed` / `resolved` / `action(NoticeAction)`. |
| `NoticeLogEvent` | `NoticeLifecycle.swift` | The `onLog` payload: a metadata-only `UserNotice` + a transition. Never carries content. |
| `NoticeDecision` | `NoticeDecision.swift` | The pure decider: `shouldPresent`, the slice functions, and the Active-only badge. |
| `NoticeCenter` | `NoticeCenter.swift` | The `@MainActor ObservableObject` that owns `entries`, runs the transitions, and fires `onLog`. |

## Actions as data
`UserNotice.actions` returns the ordered affirmative buttons for a notice, computed from
`kind` + `detail`. `.later` is appended to every notice (role `.cancel`). The ✕ close
(`.dismiss`) is NOT in this list: it stays universal chrome the surface draws separately,
the same way a window has one close control. Adding a new kind needs only an entry here, no
view edit: ui-18's `NoticeActionButtons` loops over `notice.actions` (see Rendering across
surfaces below), so the old per-kind switch is gone.

| Kind / detail | actions (in order) | roles | ✕ chrome |
|---|---|---|---|
| `oversizedImageSkipped` (advisory) | Raise limit · Disable capture · Don't show again · Later | primary · standard · destructive · cancel | yes |
| `clipboardCaptureFailed` `.unreadable` (permission) | Disable capture · Later | primary · cancel | yes |
| `clipboardCaptureFailed` `.storeWrite` (permission) | Later | cancel | yes |
| `watchedFolderAccessLost` (permission) | Grant Access… · Stop watching FOLDER · Turn off folder watching · Later | primary · standard · destructive · cancel | yes |
| `settingsReset` (advisory, fix-17) | Don't show again · Later | destructive · cancel | yes |
| `oversizedTextSkipped` (advisory, fix-19) | Raise limit · Don't show again · Later | primary · destructive · cancel | yes |
| `decryptFailure` (advisory, fix-21) | Don't show again · Later | destructive · cancel | yes |
| `secureEnclaveFallback` (advisory severity, non-suppressible, fix-21) | Later | cancel | yes |

This table covers the kinds shipped alongside feature-15/ui-18; the two ui-15 permission
kinds (`clipboardAccessNeeded`, `screenRecordingNeeded`) are documented in
[[permission-deferral-arch]] rather than duplicated here.

`decryptFailure` and `secureEnclaveFallback` (fix-21) both offer no affirmative remedy:
repair/re-key flows for a broken row are out of scope (see [[storage-arch]]), and a signing
defect has no in-app fix, so each kind's `actions` list is deliberately short (the `storeWrite`
precedent for "nothing to offer but Later"). `secureEnclaveFallback` is the one that matters
structurally: its `actions` list has no `.suppressAdvisory` entry at all, which is HOW the
no-mute guarantee shows up on every surface with no view edit -- the data-driven `ForEach
(notice.actions)` loop (see Rendering across surfaces) simply has nothing to render.

The `storeWrite` failure intentionally has no affirmative action: a disk-full or crypto
write error has no image-only remedy, so Later plus the ✕ are the only moves. The
`stopWatchingFolder` title is the one that interpolates metadata (`"Stop watching
\(folderDisplayName)"`), and the folder display name is the only thing it interpolates.

`oversizedTextSkipped` (fix-19) is `oversizedImageSkipped`'s non-image twin: same
metadata-only `Detail.oversizedText(limitBytes:sourceApp:)` shape, keyed off
`AppSettings.maxInlineTextBytes` instead of `maxImageBytes`. It deliberately drops the
"Disable capture" action -- there is no text-capture toggle to turn off, unlike clipboard
images -- so Raise limit and Don't show again are the only affirmative moves. Exactly one
advisory fires per capture: `CaptureCoordinator`'s empty-refs arm order (see
[[capture-arch]]) means `oversizedImageSkipped` wins whenever an image representation was
among those considered, even if the image itself was the one that didn't fit;
`oversizedTextSkipped` only fires for a text-only clip where every representation was
oversized.

## Lifecycle and the badge source
A live notice's presentation state is runtime state the center owns, keyed by `notice.id`,
not a field on `UserNotice` (so the notice stays a clean metadata-only value that is safe to
copy, render, and log). The four transitions are distinct:

```mermaid
stateDiagram-v2
    [*] --> Active: post
    Active --> Snoozed: snooze / Later
    Active --> Closed: dismiss / close
    Snoozed --> Active: post (re-trigger)
    Closed --> Active: post (re-trigger)
    Active --> [*]: resolve or suppress
    Snoozed --> [*]: resolve or suppress
    Closed --> [*]: resolve or suppress
```

The re-trigger re-arm is the key edge: a re-`post` of the same id always sets the entry back
to `active` (the badge returns, a closed notice re-joins the listed slice) and logs
`.reTriggered`. A repeat while already Active logs `.posted` and, for the advisory kind,
bumps the coalescing `count`.

| Transition | Method | State change | Writes `suppressedNotices`? | Removes entry? | onLog |
|---|---|---|---|---|---|
| post (new) | `post` | insert → active | no | no | `.posted` |
| post (re-arm) | `post` | snoozed/closed → active | no | no | `.reTriggered` |
| Later | `snooze` | → snoozed | no | no (stays listed) | `.snoozed` |
| ✕ close | `dismiss` | → closed | no | no (stays in inbox) | `.closed` |
| Don't show again | `suppress` | n/a | yes (advisory only) | yes (all of that kind) | `.suppressed` |
| condition cleared | `resolve` / `resolvePermission` | n/a | no | yes (every slice) | `.resolved` |

`NoticeDecision` cuts the entries into the slices the surfaces read, and the badge derives
from the Active slice alone:

- **active** (`badge`, `badgeNotice`): just posted or re-triggered. The only slice that
  lights the menu-bar icon, so a snoozed or closed notice is silent on the icon until its
  trigger re-fires.
- **listed** (`listed`, `badgeNotice(forListed:)`): active ∪ snoozed. The menu row and the
  panel banner.
- **inbox** (`inbox`): every live entry (active ∪ snoozed ∪ closed-this-session), returned
  as entries so ui-18 can style snoozed/closed differently.

Badge precedence is permission-over-advisory, and the precedence-only helper
(`badge(forActive:)`) is split out from the Active filtering so each is tested on its own.

## The onLog seam (for feature-16)
`NoticeCenter.onLog: ((NoticeLogEvent) -> Void)?` is an injected closure the app sets after
construction. It fires once per post, transition, and dispatched action, in dispatch order,
so feature-16 can reconstruct the exact sequence. The payload is a `NoticeLogEvent` holding
a `UserNotice` (metadata only by construction) and a `NoticeTransition`; the transition
carries the action token for `.action(...)`. Because the closure takes a Notifications-owned
value type, `NoticeCenter` never imports the log store and the log store never imports the
center. feature-15 ships it wired to a content-free `os.Logger` line in `AppDelegate` so the
seam is exercised; feature-16 swaps in `logStore.append`.

Two helpers keep the log trail complete without the app knowing the store:
`noteAction(_:on:)` records a functional action the app handles itself (Grant Access…, Raise
limit) as an `.action(...)` event with no entry change, and the cross-cutting
`disableClipboardImageCapture()` / `disableFolderWatching()` flip their setting and emit an
`.action(...)` event per cleared entry.

## Wiring
`AppDelegate` owns one `NoticeCenter`, built with closures over the settings store so Core
stays store-free. The `$entries` observer fans out the slices on every change: it sets
`panelVM.listedNotices = noticeCenter.listed` (an array, the panel banners) and calls
`refreshMenuBarCount`, which feeds `MenuBarController.updateState` the three slices at once,
`listedNotices: noticeCenter.listed` (fallback-menu rows), `inbox: noticeCenter.inbox`
(popover Inbox), and `badgeSeverity: noticeCenter.badgeSeverity` (the Active-only icon
badge). The interim `primaryListedNotice` single-notice accessor is no longer read by any
surface; each surface reads its own slice (see Rendering across surfaces).

The dispatch carries the specific notice, not a single "current" winner.
`handleNoticeAction(_:on:)` takes both a `NoticeAction` and the `UserNotice` the button
belongs to: `.later` → `snooze(notice)`, `.dismiss` → `dismiss(notice)`,
`.suppressAdvisory` → `suppress(notice.kind)`, the functional actions (Raise limit, Grant
Access…) read the notice's `detail`. The folder actions read the `folderID` off the exact
notice, which fixed a latent two-folders-lost bug (the removed `currentFolderNotice()` had
resolved to the last listed folder notice, so with two folders down both buttons hit one
folder). `handleNoticeOpen(_:)` fires `noticeCenter.noteOpened(notice)` then
`menuBar.openPopover(focusing: notice.id)`; the menu-bar icon popover and the right-click
fallback menu wire `onNoticeOpen` to it (`menuBar.onNoticeOpen`). The history-panel banner is
the exception (fix-08): `buildPanelIfNeeded` wires its `onNoticeOpen` LOG-ONLY to
`noticeCenter.noteOpened(notice)`, with no `handleNoticeOpen`, because the banner shows its own
notice card locally and must not open the menu-bar popover (see Rendering across surfaces).
`onNoticeAction` is still shared by all three surfaces and routes to
`handleNoticeAction(_:on:)`.

### The `settingsReset` advisory (fix-17)

One notice kind is posted from bootstrap rather than from a capture-time trigger.
`settingsStore.loadReporting()` itself runs early in `AppDelegate.bootstrap()`, but the
mapping call sits later: after `store`/`appLog`/`noticeCenter` are constructed (posting
and logging need them to exist), and before the coordinator or watcher are built.
`AppDelegate.bootstrap()` calls the pure `SettingsResetNotice.mapping(for:)` and,
if it returns non-nil, does exactly what every other trigger does: `noticeCenter.post(notice)`
plus one `appLog.info("security", logMessage)` line. The mapping fires at most once per
launch and only when the settings decode fell back on a security-relevant field; a clean
or cosmetic-only load posts nothing. `settingsReset` is `.advisory` (unlike the
watched-folder/clipboard/recording kinds above), so it is mutable through the ordinary
"Don't show again" -- muting it only silences the one-time nudge to check Settings, it
doesn't hide a denied capability the way muting a permission kind would. Decode-side
detail (the two corruption tiers, the `categoryTTLs` backfill, the metadata-only report):
[[settings-arch]].

### `decryptFailure` and `secureEnclaveFallback` (fix-21)

Both post from outside the usual capture-time trigger, and both illustrate a different edge
of the engine than anything before them.

`decryptFailure` posts from `HistoryQuery.setFailureSink`, wired once in
`AppDelegate.bootstrap()`: `HistoryQuery` (an actor, in `CopyNestCore/Storage`) never imports
the notice center or the log store, so the sink is a `@Sendable (DecryptFailureSummary) ->
Void` closure that hops to the main actor and does exactly two things, feature-16's standard
shape -- one `appLog.error` line (fires every pass, muted or not: the audit trail is not
muteable) and, only `if summary.newRowCount > 0`, one `noticeCenter.post(.decryptFailure(count:
summary.newRowCount))`. `coalescesCount` means a second post before the first is dismissed
merges into the running count rather than replacing it, so a store with a slow trickle of newly
discovered broken rows shows one growing number, not a stack of cards. See [[storage-arch]] for
the per-session ledger that decides what counts as "new" for a pass.

`secureEnclaveFallback` posts at most once per launch, also from `bootstrap()`, gated by the
pure `secureEnclaveFallbackNoticeShouldPost(provenance:isDebugBuild:)` (`Security/
MasterKeyStore.swift`): true only for `(.softwareFallback, isDebugBuild: false)`. The `#if
DEBUG` lives at this ONE wiring site, nowhere inside the notice engine itself -- release posts
strictly MORE than DEBUG (the provenance log line fires in both configurations; only the
notice is DEBUG-quiet), which is why this satisfies rather than bends the CLAUDE.md §6
no-debug-weakening rule. See [[security-arch]] for the provenance-reporting seam
(`loadOrCreateReporting()`) this decision consumes.

Both kinds' raw values are appended LAST in `NoticeKind` (the existing D1 discipline that keeps
persisted `suppressedNotices` raw strings stable across a build).

## Rendering across surfaces (ui-18)
feature-15 landed the data and the slices; ui-18 is the rendering consumer that ships them
to the live surfaces. The whole layer lives in `CopyNestUI` (the views) plus the slice
wiring in `AppDelegate`; Core stays UI-free. The one Core addition is
`NoticeCenter.noteOpened`, the only emitter of the `.opened` transition.

### The data-driven button loop
`NoticeActionButtons` (`UserNoticeView.swift`) is `ForEach(notice.actions) { descriptor in
... }`, with no per-kind branch: the old switch is gone. Each button dispatches
`(descriptor.id, notice)`, the dispatch token paired with the notice it belongs to. The ✕
close is NOT in the loop: `NoticeDismissButton` is universal chrome each surface draws
separately and emits `(.dismiss, notice)`, so "Later" (a snooze inside the action row) stays
visibly and functionally distinct from "✕" (the close). Because a permission kind's
`actions` never contains `.suppressAdvisory` (the data, from feature-15), the loop renders no
"Don't show again" button for a permission notice with no UI `if`; the no-mute guarantee
falls out of the data.

### Role to style map
`NoticeActionStyle` is a small UI enum and `noticeActionStyle(for:)` is the pure map from the
data role to a visual treatment. It is the testable seam (it mirrors `maskedDisplay ->
RowDisplayText`: a pure decision the view renders), so the table is unit-pinned in
`NoticeActionStyleTests` and the view only applies the matching SwiftUI style.

| `NoticeActionRole` | `NoticeActionStyle` | SwiftUI treatment | Example label |
|---|---|---|---|
| `.primary` | `.prominent` | `.buttonStyle(.borderedProminent)` | Raise limit, Grant Access… |
| `.standard` | `.bordered` | `.buttonStyle(.bordered)` | Disable capture, Stop watching FOLDER |
| `.destructive` | `.destructive` | `Button(role: .destructive)` + `.bordered` | Don't show again, Turn off folder watching |
| `.cancel` | `.deemphasized` | `Button(role: .cancel)` + `.borderless` | Later |

### Truncation and tooltip on compact surfaces
`NoticeSurfaceDensity` (`.popover` / `.compact`, with `truncatesLabels`) is the pure
truncation decision. `NoticeActionButtons` takes `compact: Bool`: a compact surface renders
each label `.lineLimit(1)` + `.truncationMode(.tail)` (`Stop watching ScreenshotsArchive2024`
becomes `Stop watching Screensh…`), and the full label is always the `.help` tooltip, set on
every button so a truncated one still reveals itself on hover. A button is never wrapped or
dropped, only truncated. The popover card passes `compact: false` (full labels, it is 300pt
wide); the panel banner passes `compact: true`. The AppKit fallback menu renders one
`ClosureMenuItem` per descriptor and sets `item.toolTip = descriptor.title`, so a too-long
title auto-truncates with the full text on hover. A truncated label is still metadata (a
folder display name, a byte cap), never clipboard content.

### Slice to surface routing
Each surface reads its own slice; nothing reads the interim `primaryListedNotice` anymore.

| Slice | Definition | Surface(s) | Source accessor |
|---|---|---|---|
| Active | just posted or re-triggered | menu-bar icon badge | `badgeSeverity` |
| Listed | Active ∪ Snoozed | fallback-menu rows + panel banners | `listed` |
| Inbox | Active ∪ Snoozed ∪ Closed-this-session | popover cards | `inbox` (`[NoticeEntry]`) |

So a snoozed notice keeps its banner and menu row but drops off the icon badge; a closed
notice leaves the banner and menu yet stays in the popover Inbox this session; re-triggering
re-lights everything.

```mermaid
flowchart TD
    Entries[(entries: NoticeEntry)] --> Decision[NoticeDecision slices]
    Decision --> Active[Active / badgeSeverity]
    Decision --> Listed[Listed / listed]
    Decision --> Inbox[Inbox / inbox]
    Active --> Badge[Menu-bar icon badge]
    Listed --> Menu[Fallback-menu rows]
    Listed --> Banner[Panel banners]
    Inbox --> Popover[Popover cards]
```

### Click to popover (the `.opened` transition)
A tap on a notice's BODY (the title/message region, not its buttons or ✕) fires `onOpen`, but
what opens splits by surface (fix-08):

- **History-panel banner**: the tap presents the full notice card LOCALLY, in the banner's own
  SwiftUI `.popover(arrowEdge: .top)` anchored to the banner, reusing `UserNoticeView` at
  `.popover` density (width 320). The card's action buttons dispatch through the banner's
  `onAction` → `handleNoticeAction`, the same path as the inline banner buttons, and the card
  body is inert (`onOpen == nil`), like the popover Inbox entries. The card rides
  `PanelWindow.keyWindowBelongsToPanel` (the same child-window mechanism the view-options
  popover uses), so it does NOT dismiss the floating panel. The panel's `onNoticeOpen` is
  LOG-ONLY here: `buildPanelIfNeeded` wires it to `noticeCenter.noteOpened(notice)` and nothing
  else, so a banner tap logs the open but does not open the menu-bar popover (the old bug: that
  popover anchored at the status item, away from the panel, and dismissed the floating panel).
- **Fallback-menu row and menu-bar icon popover**: the tap routes through `onNoticeOpen` →
  `AppDelegate.handleNoticeOpen`, which fires `noticeCenter.noteOpened(notice)` then
  `menuBar.openPopover(focusing: notice.id)`. That popover renders its Inbox in a
  `ScrollViewReader` and `scrollTo(focusedNoticeID)` on appear, so the clicked notice scrolls
  into view. This stays correct: it is anchored at the status item, with no floating panel to
  detach. Inbox entries inside the popover pass `onOpen == nil`, so their body tap is inert.

Either way `noteOpened` emits the `.opened` event (the feature-15 case that nothing fired until
ui-18) and touches no entry, so opening is never a dismissal: the notice stays Active, the badge
stays lit, and it stays listed.

### The popover Inbox and lifecycle styling
`MenuBarPopoverContent` renders the Inbox slice (`[NoticeEntry]`) as one `UserNoticeView` per
entry, with `state: entry.state`. `UserNoticeView` shows the full card for an Active entry,
and for a snoozed/closed entry a small "Snoozed"/"Closed" pill plus `.opacity(0.6)` so it
reads as past-tense. Each entry renders the full action loop and the ✕ regardless of state,
so a closed notice can still be acted on from the Inbox.

### Per-notice dispatch
`onNoticeAction` is `(NoticeAction, UserNotice) -> Void` on `HistoryPanelViewModel`,
`MenuBarController`, and `MenuBarPopoverContent`, and `handleNoticeAction(_:on:)` carries the
notice. Two listed notices each act on their own folder and state (the latent two-folders bug
the old single-winner lookup had). `NoticeAction` itself is unchanged: it stays the dispatch
contract, the call just carries the notice alongside it.

The companion log store (feature-16) and the Settings ▸ Logs Timeline (ui-19) are still
planned; ui-18 only fires the `.opened` and `.action(...)` events the `onLog` seam already
forwards.

## Security invariants
- **Only `suppress` writes `suppressedNotices`, only for `isSuppressible` kinds.** `snooze`,
  `dismiss`, and `resolve` are per-occurrence dismissal, never a mute. A permission kind can
  never be silenced into a broken feature, and (fix-21) a non-permission kind can be made
  equally unmuteable by the same `isSuppressible` gate -- `secureEnclaveFallback` is advisory
  SEVERITY but `isSuppressible == false`, so a standing at-rest-key downgrade can't be buried
  either. Release blocker; pinned by the suppress-guard and snooze/dismiss/resolve tests.
- **`UserNotice` carries metadata only, and `NoticeLogEvent` inherits it.** Neither has a
  content field; titles, messages, and action titles are built from kind + detail metadata
  (folder name, cap bytes, source-app name). The capture-failure reason is a fixed token, so
  a system error string (which can embed SQL + bound arguments) never reaches a notice.
  Release blocker.
- **Core stays UI-free.** The action types and the lifecycle types are Foundation-only;
  descriptors hold a dispatch id, a string, and a role, never a closure or an AppKit type.
  `NoticeCenter` is Combine-only and never imports the log store or the settings store.
- **The badge cannot be lit by a dismissed notice.** It reads the Active slice alone.
- **A permission kind, or any other non-`isSuppressible` kind, shows no mute affordance on any
  surface (ui-18, extended fix-21).** The data-driven loop renders `notice.actions`, and
  neither a permission kind's nor `secureEnclaveFallback`'s `actions` list contains
  `.suppressAdvisory`, so no surface ever draws "Don't show again" for either. No UI `if`
  enforces this; it falls out of the data, with the Core `suppress` guard as the second layer.
- **Opening a notice never changes its state (ui-18).** `noteOpened` emits `.opened` and
  touches no entry, so a click that opens the popover can never dismiss, snooze, or mute a
  notice; the badge and the listed/inbox slices are unchanged by viewing.
- **The notice surfaces show no clipboard content, so they need no screen-capture exclusion.**
  A truncated label is still metadata; the popover that hosts the Inbox is already excluded
  because it ALSO shows the last clip, and the Inbox adds no content to it.

## Tests
- `Tests/CopyNestCoreTests/NoticeActionsTests.swift`: the actions-as-data contract (per-kind
  tables, the universal `.later`, the metadata-only titles, and the "a new kind surfaces its
  actions with no view edit" proof run entirely on the Core model).
- `Tests/CopyNestCoreTests/NoticeCenterTests.swift`: the entries model, the four transitions,
  the re-trigger re-arm, the slices, the advisory coalesce-survives-rearm, the per-folder
  dedupe, the `onLog` sequence, the suppress-guard release blocker, and (ui-18) `noteOpened`
  firing exactly one `.opened` with no state/slice change (including on a snoozed entry).
- `Tests/CopyNestCoreTests/NoticeDecisionTests.swift`: the Active-only badge, the slice
  partition, the precedence helper, and the raw-value stability.
- `Tests/CopyNestUITests/MenuBarIconStateTests.swift`: the badge reads the Active severity
  input (the source being Active-only is proven at the center / decision level).
- `Tests/CopyNestUITests/NoticeActionStyleTests.swift` (ui-18): the pure role→style table
  (each `NoticeActionRole` maps to a style, none unstyled) and the `NoticeSurfaceDensity`
  truncation decision (`.compact` truncates, `.popover` does not).
- `Tests/CopyNestUITests/MenuBarPopoverModelTests.swift` (ui-18): the popover model carries
  the Inbox slice (active/snoozed/closed entries present with their state) and the
  `focusedNoticeID` from a click→popover.
- `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift` (ui-18): `listedNotices` reflects
  the fed slice, and per-notice dispatch carries the clicked notice (snoozing B leaves A).
- `Tests/CopyNestCoreTests/DecryptFailureNoticeTests.swift` (fix-21): `secureEnclaveFallback` is
  advisory severity but `isSuppressible == false` (suppress writes/removes nothing, `shouldPresent`
  stays true even with the raw value seeded into the muted set, `actions` has no
  `.suppressAdvisory`); `decryptFailure` coalesces count across repeat posts and stays
  suppressible; a suppressed `decryptFailure` still logs; the notice's title/message/actions
  carry the count only, never an id or keyID; both new kinds are the exactly-two members of
  `coalescesCount`.
- `Tests/CopyNestCoreTests/MasterKeyReportingTests.swift` (fix-21, `testFallbackNoticeDecisionIsReleaseArmedOnly`):
  `secureEnclaveFallbackNoticeShouldPost` posts only for `(.softwareFallback, isDebugBuild:
  false)`.
- `Tests/CopyNestUITests/UnreadableRowDisplayTests.swift` (fix-21, `testNewKindsHaveIcons`,
  `testHistoricalThreadReconstructsForNewKinds`): both new kinds render an icon and reconstruct
  correctly in the Settings ▸ Logs Timeline.

---
*Generated: 2026-06-27*
*Based: Sources/CopyNestCore/Notifications/{NoticeAction,UserNotice,NoticeLifecycle,NoticeDecision,NoticeCenter}.swift, Sources/CopyNestUI/{Notifications/UserNoticeView,MenuBar/MenuBarController}.swift, Sources/CopyNestApp/AppDelegate.swift, docs/plan/feature-15-notice-engine-detailed.md*
*Prompt: Document the feature-15 generic notice engine (actions as data, four-state lifecycle, slices + Active-only badge, onLog seam) as shipped; mark cross-surface rendering as ui-18 (planned).*

*Updated: 2026-06-27*
*Based: Sources/CopyNestUI/Notifications/UserNoticeView.swift, Sources/CopyNestUI/MenuBar/{MenuBarController,MenuBarPopoverContent}.swift, Sources/CopyNestUI/Panel/{HistoryPanelView,HistoryPanelViewModel}.swift, Sources/CopyNestCore/Notifications/NoticeCenter.swift (noteOpened), Sources/CopyNestApp/AppDelegate.swift, docs/plan/ui-18-notice-rendering-detailed.md, Tests/CopyNestUITests/{NoticeActionStyleTests,MenuBarPopoverModelTests,HistoryPanelViewModelTests}.swift*
*Prompt: Flip ui-18 from planned to shipped and add the "Rendering across surfaces" section: the data-driven ForEach(notice.actions) loop, the role→style map table, compact truncation + tooltip, the slice→surface routing table + mermaid, click→popover via noteOpened/.opened, the popover Inbox lifecycle styling, and the per-notice (NoticeAction, UserNotice) dispatch.*

*Updated: 2026-06-28*
*Based: Sources/CopyNestUI/Notifications/UserNoticeView.swift (NoticeBanner local card popover), Sources/CopyNestApp/AppDelegate.swift (buildPanelIfNeeded onNoticeOpen log-only vs handleNoticeOpen)*
*Prompt: fix-08. The history-panel banner tap now shows the notice card in a local popover anchored to the banner (riding PanelWindow.keyWindowBelongsToPanel, so the panel stays put) and its onNoticeOpen is log-only; the menu-bar icon popover and right-click fallback menu still open the menu-bar popover via handleNoticeOpen. Updated the Wiring and Click-to-popover sections.*

*Updated: 2026-07-24*
*Based: Sources/CopyNestCore/Notifications/{UserNotice,SettingsResetNotice}.swift, Sources/CopyNestApp/AppDelegate.swift (bootstrap), docs/plan/fix-17-ttl-settings-resilience.md*
*Prompt: fix-17 added a sixth NoticeKind, settingsReset (advisory, suppressible): a security-relevant settings-decode fallback maps to one notice + one log line via the pure SettingsResetNotice.mapping, called once from AppDelegate.bootstrap(). Added the kind to the NoticeKind row and the actions table, a new "The settingsReset advisory" subsection under Wiring, and a settings-arch cross-link.*

*Updated: 2026-07-24*
*Based: Sources/CopyNestCore/Notifications/UserNotice.swift (oversizedTextSkipped), Sources/CopyNestApp/AppDelegate.swift (postOversizedTextNotice), Sources/CopyNestCore/Logging/LogStore.swift, Sources/CopyNestUI/{Notifications/UserNoticeView,Settings/LogsViewModel}.swift, docs/components/capture-arch.md (fix-19 oversized-sibling policy)*
*Prompt: fix-19 added a seventh NoticeKind, oversizedTextSkipped (advisory, suppressible): the non-image twin of oversizedImageSkipped, keyed off maxInlineTextBytes, no "Disable capture" action. Added the kind to the NoticeKind row, a new actions-table row, a paragraph on how it differs from oversizedImageSkipped and the one-advisory-per-capture precedence, and a capture-arch cross-link both ways.*

*Updated: 2026-07-25*
*Based: Sources/CopyNestCore/Notifications/{UserNotice,NoticeCenter}.swift, Sources/CopyNestCore/Security/MasterKeyStore.swift (secureEnclaveFallbackNoticeShouldPost), Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Logging/LogStore.swift, docs/plan/fix-21-decrypt-failure-surfacing-detailed.md (section C), Tests/CopyNestCoreTests/DecryptFailureNoticeTests.swift*
*Prompt: fix-21 added two NoticeKinds: decryptFailure (advisory, suppressible, count-coalescing via the new coalescesCount property) and secureEnclaveFallback (advisory SEVERITY but the first non-suppressible advisory, via a per-kind isSuppressible override rather than a pure severity derivation). Updated the NoticeKind row, the actions table, added a "decryptFailure and secureEnclaveFallback" wiring subsection (the setFailureSink sink and the release-vs-DEBUG post gate), generalized the ui-12 no-mute invariant from "permission kind" to "non-isSuppressible kind", and added the new test files.*
