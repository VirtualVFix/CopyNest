# Fix 05 · Menu-bar + Settings UI corrections (adopt + land the in-flight UI batch)

**Track:** Fix  **Order:** 37  **Status:** Done (2026-06-28; reviewed approve, master-toggle decision extracted + truth-table tested; 772 tests green)  **Depends on:** fix-04 (commits the shared working-tree base first), ui-08/ui-16 (popover), ui-09 (settings sidebar), ui-19 (Logs), ui-07 (deny-list writer)

## Why

The five UI items from "Issues fix details" are **already implemented in the working
tree** (uncommitted, alongside fix-04's batch). Like fix-04, this plan does NOT
re-write that code: it adds the missing UI/model coverage, runs the CopyNest review
over the diff, and commits it as focused, scoped commits.

Issues covered:

3. **Logs section resized the left sidebar.** The sidebar must keep a constant width.
5. **Logs search did nothing / no search field visible.** It must filter the entries.
6. **Menu checkbox disabled the wrong thing.** It only stopped folder-watch capture;
   it must turn off ALL screen capture.
7. **Menu checkbox didn't match macOS styling.** No native fill, not right-aligned.
8. **Pause / Lock / Settings buttons wrong layout.** Must span full width, ~3x taller.
9. **"Never Capture" pane rendered nothing.** It must show its content.

## Root causes + the fix already in the tree

- **Issue 3 — sidebar reflow.** The sidebar used a width *range*
  `.navigationSplitViewColumnWidth(min: 170, ideal: 190, max: 220)`; the Logs detail's
  fixed-size segmented toolbar pickers forced a wider minimum, so the split view
  shrank the sidebar when Logs was selected. **Fix:** pin a single width
  `.navigationSplitViewColumnWidth(190)` so every section gets the same sidebar.
- **Issue 5 — search field collapse.** Search was already wired
  (`LogsViewModel.searchText` → `filter` → `timeline`, case-insensitive over message/
  category metadata); the field had `maxWidth: 220` with no minimum and the lowest
  compression resistance, so the two `.fixedSize()` pickers squeezed it to ~0 (only the
  decorative magnifier showed, which is not a button). **Fix:** give the search
  container `minWidth: 170, maxWidth: 260` + `layoutPriority(1)` so it keeps a usable,
  typable width.
- **Issue 6 — wrong capture gate (the spec's open question, now resolved in code).**
  The popover switch bound only to `screenshotAutoCaptureEnabled` (folder-watch). The
  pasteboard-screenshot/image gate `captureClipboardImages` was unreachable from the
  popover. **Fix (bug G):** the switch is now a MASTER. `toggleScreenshotCapture()`
  turns BOTH off when anything is on; turning back on re-enables only the
  permissionless clipboard-image path (`captureClipboardImages`), leaving folder-watch
  user-controlled in Settings ▸ Capture (it needs an explicit folder grant, never
  silently re-armed). The model is fed `captureClipboardImages ||
  screenshotAutoCaptureEnabled` so the switch reflects whether ANY capture is on.
  Label: "Capture screenshots & images".
- **Issue 7 — styling.** The toggle was already `.toggleStyle(.switch)` but a bare
  leading-label, small, left-aligned control. **Fix:** `Toggle(isOn:) { Label(...,
  systemImage: "camera.viewfinder") }.toggleStyle(.switch).frame(maxWidth: .infinity)`
  — label + icon leading, native switch pushed to the trailing edge (the design's
  `flex:1` label), standard macOS switch fill.
- **Issue 8 — quick buttons.** Were small text-only bordered buttons hugging their
  labels. **Fix:** a `quickButton(_:systemImage:action:)` helper — each is
  `VStack(icon, label).frame(maxWidth: .infinity).padding(.vertical, 9)` with
  `.buttonStyle(.bordered)`, so the three share the full width equally and stack an
  icon over the label (~3x taller). Matches `docs/ui/ux-design.html` #s1 "Menu bar &
  menu" (`.qbtn { flex:1; flex-direction:column; padding:9px 4px }`).
- **Issue 9 — Never Capture empty.** The deny-list `Section` body was only a `ForEach`
  over `deniedBundleIDs`, so an empty set rendered a bare header, and Settings had no
  way to add an app. **Fix:** an empty-state line + an "Add app…" button
  (`NSOpenPanel` scoped to /Applications, reads `Bundle(url:).bundleIdentifier`), and
  rows now show a friendly `appDisplayName(forBundleID:)`. (This is where the launch
  compile error `displayName(forPath:)` → `atPath:` was; verify it's fixed.)

## Design source of truth (Issue 8)

`docs/ui/ux-design.html`, section `#s1` "Menu bar & menu" — the promoted popover. CSS
`.mb-pop .quick .qbtn { flex:1; flex-direction:column; gap:5px; padding:9px 4px;
font-size:11px; }` (same in `menubar.html` / `gallery.html`).

## Changes (already in the working tree — verify, don't rewrite)

- `Sources/CopyNestUI/Settings/SettingsView.swift` — fixed sidebar width (3); deny-list empty-state + Add app (9).
- `Sources/CopyNestUI/Settings/LogsTab.swift` — search field min-width + priority (5).
- `Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift` — master toggle label (6), native switch (7), `quickButton` (8).
- `Sources/CopyNestApp/AppDelegate.swift` — `toggleScreenshotCapture` flips both gates (6); model fed combined state.
- docs: `docs/ui-design.md`, `docs/feature-implementation.md` already touched by the agent.

## Loop work to do (review-and-land, not red-green rewrite)

- **Coverage gap (Issue 6, the security-relevant one).** Add a unit over
  `toggleScreenshotCapture`'s decision: anything-on → both off; all-off → clipboard
  images on, folder-watch left off. The popover exposes `screenshotCaptureBinding` /
  the model field as the test seam; the combined-state feed should be pinned so a
  future change can't quietly turn the master back into a folder-only switch.
- **Coverage gap (Issue 9).** A unit on `appDisplayName(forBundleID:)` fallback (an
  unknown bundle id returns itself). `addDeniedApp`'s `NSOpenPanel` isn't unit-drivable;
  cover the insert-into-`deniedBundleIDs` path through the settings model.
- The other four are SwiftUI-body layout changes (review-verified, not unit-tested) —
  confirm no regression and that `swift test` stays green.
- Run `/simplify` over the diff, then the `copynest-review-changes` pass (Issue 6 is
  security-relevant: it widens what the popover can switch off — confirm it can only
  REDUCE capture from the popover, never silently enable folder-watch).
- **Commit as focused commits** (CLAUDE.md §8): (a) menu-bar master capture toggle +
  native switch + full-width quick buttons [6,7,8]; (b) Logs/Settings layout — fixed
  sidebar + search width [3,5]; (c) Never Capture empty-state + add-app [9]; (d) the
  doc sync, folded into the relevant commit.

## Security notes

- The deny list holds app bundle identifiers (metadata); the Add-app control stores
  only the bundle id, never clipboard content. Logs search filters message/category
  metadata only.
- The master toggle only ever turns capture OFF from the popover and re-enables only
  the permissionless clipboard-image path; it never auto-grants folder access.

## Done when

- `swift build` + `swift test` green (baseline + the two added coverage cases).
- The Settings sidebar is identical width on every section, including Logs.
- The Logs search field is visible/typable and filters the list; clearing restores it.
- The popover switch off stops BOTH clipboard-image and folder-watch capture; on
  re-enables clipboard images (folder-watch stays user-controlled). The switch sits
  trailing with a leading label and reads as a native macOS switch.
- Pause / Lock / Settings fill the popover width, ~3x taller, icon over label.
- The Never Capture pane shows entries, an empty-state line when none, and a working
  Add app… control.
- The batch is committed as the focused commits above.

## Find the detail

- code: the files listed above.
- design: `docs/ui/ux-design.html` #s1 (quick row).
- plans: ui-08, ui-16, ui-09, ui-19, ui-07.
- `CLAUDE.md` §6 (metadata only), §8 (focused commits).
