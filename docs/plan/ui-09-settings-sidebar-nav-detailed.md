# UI 09 · Settings sidebar nav: detailed implementation plan

**Track:** UI  **Order:** 16  **Status:** Done* (2026-06-13; user live pass pending)  **Depends on:** ui-01 (adds the View tab and `ViewSettingsControls`, the one shared view this refactor must not break)
**Companion to:** `docs/plan/ui-09-settings-sidebar-nav.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (ffac59a). It is a SMALL, low-risk
**shell** change: the Settings window moves from a top `TabView` to a `NavigationSplitView`
sidebar. One sentence frames it: **a pure `SettingsSection` enum (CaseIterable, a title +
SF Symbol per case, in the existing tab order) drives a sidebar `List(selection:)`, and the
detail pane `switch`es on the selection to render the SAME tab bodies that exist today,
unchanged.** No new settings content, no new control, no data-flow change, no security
surface. The only things that could break are a moved binding or the `ViewSettingsControls`
sharing, so those are the entire risk surface.

## Overview

What exists at HEAD that this plan rearranges:

- `Sources/CopyNestUI/Settings/SettingsView.swift` is one `TabView` with six
  `.tabItem`-tagged children: `GeneralTab`, `ViewTab`, `CaptureTab`, `SecurityTab`,
  `SyncTab`, `KeyboardTab` (in that order), wrapped in `.frame(width: 580, height: 480)`
  `.padding(20)`. Each child is a `private struct ... : View` whose body is a `Form`, and
  each takes `@Binding var settings: AppSettings` (except `KeyboardTab`, which takes no
  binding). The `.tabItem { Label(title, systemImage:) }` already carries the exact title
  and SF Symbol the sidebar needs:

  | Order | Tab struct | Title | SF Symbol |
  |---|---|---|---|
  | 1 | `GeneralTab` | General | `gearshape` |
  | 2 | `ViewTab` | View | `slider.horizontal.3` |
  | 3 | `CaptureTab` | Capture | `doc.on.clipboard` |
  | 4 | `SecurityTab` | Security | `lock` |
  | 5 | `SyncTab` | Sync | `icloud` |
  | 6 | `KeyboardTab` | Keyboard | `keyboard` |

- `ViewTab` wraps `ViewSettingsControls` (the view shared verbatim with the panel's
  view-options popover, ui-01). The shared view is a top-level `struct`, NOT nested in
  `ViewTab`; the refactor never touches it. `ViewTab` itself is the only thing that moves,
  and it keeps wrapping `ViewSettingsControls` exactly as now.
- `SecurityTab` and `KeyboardTab` use `KeyboardShortcuts.Recorder(for: .showHistory)` and
  `(for: .panicLock)` (the ⌥⌘V and ⌃⌥⌘L recorders from feature-02 / feature-05). They are
  inside the tab bodies and move with them untouched. `CaptureTab` embeds
  `WatchedFoldersList`; it moves untouched too.
- The Settings window is NOT the SwiftUI `Settings` scene at runtime. `CopyNestApp.swift`
  declares a `Settings { SettingsRoot(...) }` scene, but `AppDelegate.openSettings()` hosts
  `SettingsRoot` in a hand-rolled `NSWindow` (`NSHostingController(rootView:)`) because the
  scene never surfaces for an `.accessory` app. That window sets `title`, `styleMask =
  [.titled, .closable, .miniaturizable]` (note: **not `.resizable`**), `center()`s, and sets
  **no explicit content size** - its size comes entirely from the SwiftUI root's `.frame`.
  So the window grows simply by changing the `.frame` in `SettingsView`; no `AppDelegate`
  edit is required for sizing, and there is no SwiftUI-`Settings`-scene `.frame` to touch
  for the live window.
- `SettingsRoot` (`CopyNestApp.swift`) is the data seam: it builds a two-way
  `Binding<AppSettings>` whose setter calls `delegate.update(settings:)` (publish + persist
  via `SettingsStore` + fan-out to the live panel, ui-01 / infra-01). `SettingsView` writes
  through `$settings`; the refactor keeps that binding chain byte-for-byte.

The binding rules this plan inherits (and must not break):

- **ui-01:** `ViewSettingsControls` is one source of truth, used verbatim by the View tab
  AND the panel popover; the two surfaces can never drift. The refactor moves `ViewTab`, not
  `ViewSettingsControls`.
- **ui-01 / infra-01:** every control binds through `$settings` up to
  `delegate.update(settings:)`, which persists and fans out. Moving a control from a tab body
  to a section body does NOT change the binding it holds; the writes still flow through the
  one setter.
- **CLAUDE.md §5:** macOS 15 floor. `NavigationSplitView` is available (macOS 13+), so it can
  be used unconditionally with no `if #available`.

## The design decisions, locked

1. **The shell: `NavigationSplitView`, not `TabView(.sidebar)` and not an
   `NSViewController` split.** A two-column `NavigationSplitView` (sidebar `List` + detail
   pane) is the native macOS 15 settings-sidebar idiom, is what the ux #11 "Build" note names
   explicitly, and keeps the whole window in SwiftUI (no AppKit split controller, no second
   hosting view). `TabView(.tabViewStyle(.sidebarAdaptable))` exists but is iOS-leaning and
   gives less control over the macOS sidebar look; `NavigationSplitView` is the right tool and
   the doc's stated target. Structure: a pure `SettingsSection` enum drives the sidebar list,
   a `@State` selection holds the current section, the detail pane `switch`es on it. The enum
   + the section list is the one testable seam.

2. **Content preservation: the six tab bodies stay as the six `private struct`s, rendered in
   the detail pane.** NOTHING in any tab body changes. The cheapest, most faithful refactor is
   to keep `GeneralTab`/`ViewTab`/`CaptureTab`/`SecurityTab`/`SyncTab`/`KeyboardTab` exactly as
   they are (same names, same bodies, same bindings, same `ViewSettingsControls` reuse) and
   only change how they are SELECTED: the `TabView { ... .tabItem }` becomes a
   `NavigationSplitView` whose detail `switch`es the selected `SettingsSection` to the matching
   struct. No extraction, no rename, no body edit - the diff is mechanical and confined to
   `SettingsView.body` plus the new enum. (The structs are already top-level in the file, so
   nothing needs to be lifted out of a closure.)

3. **Window sizing: widen the SwiftUI root frame to ~720×480; no `AppDelegate` change.** The
   live window takes its size from the root view's `.frame` (the AppDelegate window sets no
   content size). The ux #11 spec calls for **720pt with the sidebar**, so change
   `.frame(width: 580, height: 480)` to a sidebar-appropriate frame. Use a flexible width with
   a 720 ideal so the sidebar + a grouped `Form` both breathe:
   `.frame(minWidth: 680, idealWidth: 720, maxWidth: 820, minHeight: 460, idealHeight: 480,
   maxHeight: 700)`, and drop the outer `.padding(20)` (the sidebar layout and the grouped
   `Form` supply their own insets; a 20pt pad around a split view looks wrong). The window
   style mask stays `[.titled, .closable, .miniaturizable]` - non-resizable, so the ideal frame
   is what the user sees; the min/max only matter if a later change adds `.resizable`. **The
   panel's view-options popover is a SEPARATE surface** (it hosts `ViewSettingsControls` from
   `HistoryPanelView`, not `SettingsView`) and is not touched by this frame change - confirm by
   absence: this plan edits only `SettingsView.swift`'s own frame.

4. **Selection persistence: default General, persisted across opens via `@SceneStorage`.** The
   selected section is a small, low-stakes piece of UI state; persisting it so reopening
   Settings returns to the last-viewed section is the macOS-native behavior and a one-property
   touch. Use `@SceneStorage("settings.selectedSection") private var selectedSection:
   SettingsSection = .general` (the enum is `String`-`RawRepresentable`, which `@SceneStorage`
   requires). Default is `.general` (matches today's first tab and the ux #11 default). If a
   stored raw value ever fails to decode (e.g. a renamed case), `@SceneStorage` falls back to
   the default `.general` - safe. (`@SceneStorage` over `@State`: the window is a single reused
   NSWindow living for the app lifetime, so even a plain `@State` would persist within a
   session; `@SceneStorage` additionally survives state restoration and reads cleanly. The cost
   is one property wrapper.)

5. **State restoration / `AppStorage` bindings: preserved verbatim.** The existing settings
   bindings (`$settings.launchAtLogin`, `$settings.maxItems`, the TTL pickers, the recorders,
   etc.) all flow up through `SettingsRoot`'s `Binding<AppSettings>` setter into
   `delegate.update(settings:)`. The refactor moves VIEWS, not DATA: a control that lived in
   `CaptureTab`'s `Form` still lives in `CaptureTab`'s `Form` (now rendered in the detail pane
   instead of a tab), holding the same `$settings.…` binding. No binding is rewritten, no new
   `@AppStorage`/`@SceneStorage` is introduced for any setting (the one new `@SceneStorage` is
   for the sidebar selection only, never for an `AppSettings` field). The data path is
   identical before and after.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Add the `SettingsSection` enum; rewrite `SettingsView.body` from `TabView` to `NavigationSplitView` (sidebar `List` + detail `switch`); widen the frame, drop the outer padding. The six tab `private struct`s, `ViewSettingsControls`, `CategoryTTLRow`, `LabeledRow` are unchanged. |
| `Tests/CopyNestUITests/SettingsSectionTests.swift` **(new)** | Pure tests over the enum: all cases have a non-empty title + SF Symbol, `allCases` order matches the spec, raw values are stable (so `@SceneStorage` round-trips). |
| `docs/feature-implementation.md` | §2 status row "Settings: sidebar nav (variant B)" Planned → Shipped; §9 "Settings: View tab + sidebar nav" paragraph → past tense. |
| `docs/ui-design.md` §8 | Status line and intro: the window is now a sidebar `NavigationSplitView` (~720pt), not a top `TabView`; keep the section mockups (their content is unchanged). |

**No `AppDelegate.swift` change.** The Settings window already derives its size from the
SwiftUI root frame and sets no content size, so widening happens in `SettingsView`. The
window style mask, the `.regular`↔`.accessory` policy dance, and the reuse logic are all
untouched.

**No `CopyNestApp.swift` change.** The `Settings { SettingsRoot(...) }` scene and the
`SettingsRoot` binding seam are untouched; the refactor lives entirely inside the view
`SettingsRoot` already hosts.

Untouched on purpose: `ViewSettingsControls` (the shared view - moving `ViewTab` does not
touch it), `HistoryPanelView.swift` (the panel's view-options popover is a separate host of
`ViewSettingsControls`), `WatchedFoldersList.swift` (rides inside `CaptureTab` unchanged),
`Settings.swift` (no new field), the two `KeyboardShortcuts.Recorder`s (inside the bodies
that move whole).

## Implementation steps

### Step 1: the `SettingsSection` enum (the pure, testable seam)

In `Sources/CopyNestUI/Settings/SettingsView.swift`, above `SettingsView`. `String`-raw
(for `@SceneStorage` + `List` selection), `CaseIterable` in the existing tab order, with a
title and SF Symbol per case taken verbatim from today's `.tabItem` labels:

```swift
/// The Settings sidebar sections, in display order (matches the pre-refactor TabView).
/// Pure and CaseIterable so the sidebar list and the detail switch read one source, and
/// the order/labels are unit-tested. String-raw so it drives List(selection:) and
/// @SceneStorage; raw values are stable identifiers (renaming a case would reset a
/// persisted selection to .general, which is safe - see the test).
enum SettingsSection: String, CaseIterable, Identifiable {
    case general, view, capture, security, sync, keyboard

    var id: String { rawValue }

    var title: String {
        switch self {
        case .general:  return "General"
        case .view:     return "View"
        case .capture:  return "Capture"
        case .security: return "Security"
        case .sync:     return "Sync"
        case .keyboard: return "Keyboard"
        }
    }

    var systemImage: String {
        switch self {
        case .general:  return "gearshape"
        case .view:     return "slider.horizontal.3"
        case .capture:  return "doc.on.clipboard"
        case .security: return "lock"
        case .sync:     return "icloud"
        case .keyboard: return "keyboard"
        }
    }
}
```

### Step 2: the `NavigationSplitView` shell

Replace `SettingsView.body` (the `TabView { ... }.frame(...).padding(20)`) with a
sidebar + detail split. The sidebar is a `List` bound to the persisted selection; the
detail pane renders the matching tab body (the SAME structs, unchanged):

```swift
public struct SettingsView: View {
    @Binding var settings: AppSettings
    @SceneStorage("settings.selectedSection") private var selectedSection: SettingsSection = .general

    public init(settings: Binding<AppSettings>) {
        self._settings = settings
    }

    public var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: $selectedSection) { section in
                Label(section.title, systemImage: section.systemImage)
                    .tag(section)
            }
            .navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)
        } detail: {
            detail(for: selectedSection)
                .formStyle(.grouped)   // grouped-box look for every section (ux #11)
                .navigationTitle(selectedSection.title)
        }
        .frame(minWidth: 680, idealWidth: 720, maxWidth: 820,
               minHeight: 460, idealHeight: 480, maxHeight: 700)
    }

    @ViewBuilder
    private func detail(for section: SettingsSection) -> some View {
        switch section {
        case .general:  GeneralTab(settings: $settings)
        case .view:     ViewTab(settings: $settings)
        case .capture:  CaptureTab(settings: $settings)
        case .security: SecurityTab(settings: $settings)
        case .sync:     SyncTab(settings: $settings)
        case .keyboard: KeyboardTab()
        }
    }
}
```

Notes the implementer should not re-litigate:
- `List(_:selection:)` with a `RawRepresentable & Hashable` selection is the standard sidebar
  pattern; `.tag(section)` makes each row selectable to its case. Selection is never nil here
  (the list is finite and `selectedSection` is non-optional), so there is no empty-detail state
  to design.
- `.formStyle(.grouped)` is applied once on the detail container so every section's `Form`
  gets the grouped-box look the ux #11 spec asks for, with no per-tab edit. (The bodies are
  already `Form`s; this only styles them.)
- `.navigationTitle(section.title)` gives the detail pane a header that tracks the selection,
  matching the macOS System Settings look. Cosmetic; safe to drop if it reads oddly in the live
  pass.
- The sidebar column width is pinned narrow (170-220) so the detail pane keeps the bulk of the
  ~720pt width for the grouped forms.

### Step 3: keep the six tab bodies exactly as they are

No change. `GeneralTab`, `ViewTab`, `CaptureTab`, `SecurityTab`, `SyncTab`, `KeyboardTab`,
`ViewSettingsControls`, `CategoryTTLRow`, and `LabeledRow` stay byte-for-byte. `ViewTab` still
wraps `ViewSettingsControls(settings: $settings)`; `SecurityTab`/`KeyboardTab` still hold the
`KeyboardShortcuts.Recorder`s; `CaptureTab` still embeds `WatchedFoldersList`. The whole point
is that the detail `switch` calls them with the same bindings the `TabView` did.

### Step 4: doc sync

- `docs/feature-implementation.md`: §2 status row "Settings: sidebar nav (variant B)" Planned
  → **Shipped** (`Settings/SettingsView.swift`, `NavigationSplitView`); §9 "Settings: View tab
  + sidebar nav" paragraph rewritten to past tense (the View tab shipped in ui-01; the sidebar
  ships here), noting the shell is a `NavigationSplitView` and the bodies were reused unchanged.
- `docs/ui-design.md` §8: the **Status** line and intro paragraph update - the window is now a
  sidebar `NavigationSplitView` (~720pt, six sections General · View · Capture · Security · Sync
  · Keyboard), not a top `TabView`. Keep the existing per-section ASCII mockups (their content
  did not change); only the framing sentence about the chrome changes.

## Security / invariants note

There is **no security surface here.** This refactor moves views inside the Settings window;
it reads and writes nothing new, touches no clipboard content, no Keychain, no entitlement, no
capture/skip path, and nothing leaves the device. State that plainly.

The only invariants to protect are the two the prompt names:

- **`ViewSettingsControls` sharing stays intact.** The View tab and the panel's view-options
  popover must keep rendering the SAME `ViewSettingsControls`. This refactor moves `ViewTab`
  (which wraps the shared view) but never edits `ViewSettingsControls` itself, and never touches
  `HistoryPanelView` (the popover's host). The two surfaces still bind to the same view; they
  cannot drift. (Review check: confirm `ViewSettingsControls` is unchanged and still referenced
  by both `ViewTab` and the panel popover.)
- **Every settings binding is preserved verbatim.** Each control still holds its `$settings.…`
  binding and still writes up through `SettingsRoot`'s setter into `delegate.update(settings:)`
  (publish + persist + fan-out). No binding is rewritten; the data path is identical. (Review
  check: each of the six bodies is unchanged and the detail `switch` passes `$settings` to the
  five that take it.)

## Non-goals

- **No new settings content and no new control.** This is a shell-only refactor. No new tab,
  no new toggle, no new `AppSettings` field, no re-enabling of a disabled control. (The General
  tab's still-disabled "Show menu-bar icon" / "Start panel in search-focused mode" group stays
  disabled; wiring those is its own future work.)
- **No reordering or renaming of sections.** The order matches both the current `TabView` and
  the ux #11 spec (General · View · Capture · Security · Sync · Keyboard).
- **No change to the panel's view-options popover.** It is a separate host of
  `ViewSettingsControls`; it keeps its current presentation.
- **No `AppDelegate`/`CopyNestApp` change.** Window hosting, the activation-policy dance, and
  the `Settings` scene + `SettingsRoot` binding seam are untouched. The window does not gain
  `.resizable` (the min/max frame only matters if a later plan adds it).
- **No deep-link to a specific section.** Opening Settings lands on the last-viewed section
  (or General); jumping straight to, say, Security from a menu item is separate polish if ever
  requested.

## Test plan

XCTest. The `SettingsSection` enum is pure and headlessly testable; the `NavigationSplitView`
shell, the bindings, and the `@SceneStorage` persistence need a live window and are
review-/live-verified (a SwiftUI view's selection and binding flow cannot be asserted headlessly
without hosting the view, which the UI-test target does not do for Settings today).

### `SettingsSectionTests.swift` (new, UI target, ~5 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testAllCasesInSpecOrder` | `SettingsSection.allCases == [.general, .view, .capture, .security, .sync, .keyboard]` (the sidebar order, View between General and Capture) |
| 2 | `testEveryCaseHasNonEmptyTitle` | each case's `title` is non-empty and matches the pre-refactor `.tabItem` label (General/View/Capture/Security/Sync/Keyboard) |
| 3 | `testEveryCaseHasSystemImage` | each case's `systemImage` is non-empty and matches the pre-refactor `.tabItem` symbol (`gearshape`/`slider.horizontal.3`/`doc.on.clipboard`/`lock`/`icloud`/`keyboard`) |
| 4 | `testRawValuesAreStableForSceneStorage` | each case's `rawValue` equals its expected string and `SettingsSection(rawValue:)` round-trips, so a persisted `@SceneStorage` selection decodes back to the same case |
| 5 | `testIDMatchesRawValue` | `id == rawValue` for every case (the `List`/`Identifiable` contract) |

### Verified by review / live pass, not unit test

- **The `NavigationSplitView` shell** renders the sidebar list from `allCases` and the detail
  `switch`es to the matching tab body: review confirms the `switch` is exhaustive and passes
  `$settings` to the five binding-taking bodies; the live pass confirms the sidebar shows six
  rows and clicking each swaps the detail.
- **Bindings still write through.** Review confirms each tab body is unchanged and still holds
  its `$settings.…` bindings; the live pass confirms toggling a control (e.g. Launch at login,
  or a TTL picker) still persists across a reopen (proves the `delegate.update(settings:)` path
  is intact).
- **`ViewSettingsControls` sharing.** Review confirms `ViewSettingsControls` is unchanged and
  still rendered by both `ViewTab` and the panel popover; the live pass confirms a View-tab
  change reflects in the panel popover (and vice versa), exactly as before the refactor.
- **`@SceneStorage` selection persistence.** Live pass: open Settings, click Security, close,
  reopen - it returns to Security (not General). First-ever open lands on General.
- **Window size.** Live pass: the window opens ~720pt wide with the sidebar, the grouped forms
  read correctly, and the title-bar/traffic-light chrome is intact.

Suite count: 400 → **~405** (5 new pure enum cases). Modest growth is expected for a shell
refactor; green is the bar. No ripple in the existing suite (no behavior moves; the enum is
additive and the tab bodies are unchanged).

## UI verification note

This loop runs **no live automation.** The visual sidebar check is handed to the user (per the
standing preference: ask before any `copynest-ui-automation` pass; the user often verifies live
UI themselves). User live checklist:

1. Open Settings (⌘, or the menu): a sidebar lists six sections - General, View, Capture,
   Security, Sync, Keyboard - with the General detail shown, window ~720pt wide.
2. Click each section in turn: the detail pane swaps to that section's content (every control
   from the old tab is present and works - toggles, pickers, the slider, the two shortcut
   recorders, the watched-folders list, the denied-app list).
3. Change a setting (e.g. Launch at login, or a category TTL), close Settings, reopen: the
   change stuck (persistence path intact) AND the sidebar returns to the section you left
   (`@SceneStorage`).
4. The View section's controls still match the panel's view-options popover: flip one in the
   View section, open the panel popover, confirm it reflects (and vice versa) - the shared
   `ViewSettingsControls` did not drift.

## Done-criteria checklist

Restated from `ui-09-settings-sidebar-nav.md` "Done when":

- [ ] **Settings opens with a sidebar.** *Verify:* the `NavigationSplitView` shell (review) +
      `SettingsSectionTests` 1-5 for the section model + live check 1.
- [ ] **Every existing tab still works.** *Verify:* the detail `switch` renders the six
      unchanged bodies with their `$settings` bindings (review) + live check 2; the
      `ViewSettingsControls` sharing holds (review + live check 4); settings persist through the
      unchanged `delegate.update(settings:)` path (live check 3).
- [ ] **`swift build` and `swift test` green (~405), zero warnings.**

## Risks / open questions

1. **`@SceneStorage` in a hand-hosted `NSWindow`.** Settings is hosted via
   `NSHostingController` in an AppKit window, not a SwiftUI `WindowGroup`/`Settings` scene.
   `@SceneStorage` is documented against SwiftUI scenes; in a hosted view it should still
   persist for the window's lifetime (the window is reused, never released), but cross-launch
   restoration is not guaranteed in this hosting shape. The behavior degrades gracefully to
   "resets to General on a cold launch", which is acceptable. If the live pass shows the
   selection not persisting even within a session, fall back to a plain `@State` (still persists
   within the session because the window is reused) - a one-line change with no other effect.
2. **Grouped `Form` width under the sidebar.** A grouped `Form` in the detail pane wants room;
   at the 720pt ideal with a ~190pt sidebar the content pane is ~510pt, which fits the existing
   forms (the widest fixed-width labels are 200pt in `KeyboardTab`/`LabeledRow`). If a section
   looks cramped in the live pass, nudge `idealWidth` up toward the 820 max; the min/max frame
   already allows it. The window is non-resizable, so the ideal is what ships.
3. **Dropping the outer `.padding(20)`.** The old `TabView` had a 20pt pad; the split view and
   grouped forms supply their own insets, so the pad is removed. If the live pass shows the
   content hugging an edge, a small `.padding` on the detail container (not the whole split) is
   the fix - but grouped `Form` insets usually make it unnecessary.
4. **No live automation this loop.** Correctness of the shell (sidebar renders, detail swaps,
   bindings persist, sharing holds) is the user's live check; the enum (the only headlessly
   testable part) is unit-covered. This matches the plan's small scope.

---
*Generated: 2026-06-13 00:00:00*
*Based: docs/plan/ui-09-settings-sidebar-nav.md, docs/plan/PROGRESS.md (ui-01 View tab + ViewSettingsControls one-source-of-truth, infra-01 settings persistence + the update(settings:) fan-out path), docs/feature-implementation.md §2/§9, docs/ui-design.md §8, docs/ui/ux-design.html #11 (variant B sidebar: NavigationSplitView, 720pt, View between General and Capture, grouped Form), CLAUDE.md §5/§7, source at HEAD ffac59a: Sources/CopyNestUI/Settings/SettingsView.swift (the TabView + six tab structs + ViewSettingsControls), Sources/CopyNestUI/Settings/WatchedFoldersList.swift, Sources/CopyNestApp/CopyNestApp.swift (SettingsRoot binding seam), Sources/CopyNestApp/AppDelegate.swift (openSettings hand-hosted NSWindow, no content size set); format model: docs/plan/ui-07-row-action-menu-detailed.md*
*Prompt: Expand the ui-09 light plan into an implementation-ready plan for a small, low-risk shell refactor: the Settings window moves from a top TabView to a NavigationSplitView sidebar driven by a pure CaseIterable SettingsSection enum (title + SF Symbol per case, in the existing tab order, the testable seam), the detail pane switches the selection to render the SIX existing tab bodies unchanged (preserving ViewSettingsControls sharing and every $settings binding), the root frame widens to ~720pt with no AppDelegate change, and the selection persists via @SceneStorage (default General). No new settings content, no security surface. Test growth from 400 to ~405 (the enum, unit-tested; the shell and bindings review-/live-verified).*
