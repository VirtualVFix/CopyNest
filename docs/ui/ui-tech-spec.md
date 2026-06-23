# CopyNest UI Tech Spec
#copynest/ui #design #reference

**Companion docs**:

> [[ui-design]]: ASCII screen inventory, interaction / smart-paste model, shipped-vs-planned per surface. These HTML mockups supersede its sketches visually.
> [[design]]: architecture, security, storage, sync, platform targeting.

This document maps the high-fidelity HTML mockups in `docs/ui/` to the real SwiftUI / AppKit code in `Sources/CopyNestUI/`. For each surface it gives the recommended variant, the Swift type that owns it today, what is net-new versus already shipped, and the native materials, SF Symbols, and macOS 15 APIs to use. The mockups are the visual target; this is the build sheet.

Targeting: **macOS 15 (Sequoia)**, dark mode first. Gate any newer-than-15 API behind `if #available`. See [[design]] §0 for the version matrix.

## Links
- [Apple HIG — macOS](https://developer.apple.com/design/human-interface-guidelines/designing-for-macos)
- [SF Symbols](https://developer.apple.com/sf-symbols/)
- [NSVisualEffectView](https://developer.apple.com/documentation/appkit/nsvisualeffectview)
- [LocalAuthentication](https://developer.apple.com/documentation/localauthentication)

**Internal**:

- docs/ui/index.html — the mockup gallery (open this first)
- docs/ui/assets/styles.css — design tokens mirrored below
- Sources/CopyNestUI/Panel/HistoryPanelView.swift
- Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift
- Sources/CopyNestUI/Panel/HistoryRowView.swift
- Sources/CopyNestUI/Panel/PanelWindow.swift
- Sources/CopyNestUI/MenuBar/MenuBarController.swift
- Sources/CopyNestUI/Settings/SettingsView.swift
- Sources/CopyNestUI/Onboarding/OnboardingView.swift
- Sources/CopyNestUI/Components/CategoryPill.swift

## How to read this

Each surface section is: **Mockup** (the file) → **Owns it today** (Swift) → **Recommended** (variant pick) → **Build** (what changes) → **APIs / Symbols**. A status tag follows the §6 ([[ui-design]]) convention: SHIPPED, PARTIAL, PLANNED.

## Design system: tokens to SwiftUI

The CSS tokens in `assets/styles.css` are stand-ins for native values. Do not hard-code the hex; pull from semantic `NSColor` / `Color` so Dark Mode, Increase Contrast, and the user's accent all track automatically.

| Mockup token | Native equivalent | Note |
|---|---|---|
| `--label` / `--label-2/3/4` | `Color.primary` / `.secondary` / `NSColor.tertiaryLabelColor` / `.quaternaryLabelColor` | Never literal white-with-opacity in code. |
| `--accent` `#0a84ff` | `Color.accentColor` (system blue) | User-overridable in System Settings; do not pin blue. |
| `--panel-fill` + `--panel-blur` | `NSVisualEffectView` material `.hudWindow` (or `.menu`) behind the panel | SwiftUI: bridge via `NSViewRepresentable`, or `.background(.ultraThinMaterial)` as a fallback. |
| `--window` / `--window-bar` | default window background / titlebar | Standard `NSWindow`, not a custom fill. |
| `--card` / `--group` | `Form` + `.formStyle(.grouped)` inset group | Settings rows should be a real `Form`, see Settings section. |
| `--sep` | `Divider()` / `NSColor.separatorColor` | |
| `--t-*` (per-type colors) | the `Color` switch already in `HistoryRowView.swift` | credential=red, link=blue, code=purple, image=pink, color=indigo, text/file=secondary. Keep this map. |
| `--r-panel` 12 / `--r-card` 8 / `--r-control` 6 | `clipShape(RoundedRectangle(cornerRadius:))` | macOS control radius is ~6; window/panel ~10-12. |
| `.switch` `.radio` `.check` `.popup` `.slider` | `Toggle` `.radioGroup` `Picker` / `Picker(.menu)` / `Slider` | Use stock controls; the mockup styling just mirrors them. |
| Mockup SVG icons | SF Symbols (table below) | The sprite approximates SF Symbols; ship the real font. |

### Icon map (mockup id → SF Symbol)

| Mockup `#i-*` | SF Symbol | Used in |
|---|---|---|
| `i-clipboard` | `doc.on.clipboard` | menu-bar icon, text/welcome |
| `i-search` | `magnifyingglass` | search field |
| `i-x` | `xmark` | close |
| `i-text` | `text.alignleft` | text chip |
| `i-link` | `link` | link chip |
| `i-photo` | `photo` | image chip / thumb |
| `i-code` | `chevron.left.forwardslash.chevron.right` | code chip |
| `i-key` | `key.fill` | credential chip, deny-list |
| `i-lock` | `lock.fill` | lock, security |
| `i-palette` | `paintpalette` | color chip |
| `i-pin` | `pin.fill` | pinned marker |
| `i-timer` | `timer` | TTL countdown |
| `i-keyboard` | `keyboard` | onboarding, keyboard tab |
| `i-icloud` / `i-icloud-lock` | `icloud` / `lock.icloud.fill` | sync |
| `i-gear` | `gearshape` | settings |
| `i-plus` / `i-minus-circle` | `plus` / `minus.circle` | add/remove rows |
| `i-check` / `i-check-circle` | `checkmark` / `checkmark.circle.fill` | toggles, status |
| `i-warn` | `exclamationmark.triangle.fill` | recording banner |
| `i-touchid` | `touchid` | reveal / lock |
| `i-trash` `i-tag` `i-pencil` `i-save` | `trash` `tag` `pencil` `square.and.arrow.down` | row actions |
| `i-arrow-ur` | `arrow.up.forward` | open URL |
| `i-return` | `return` | paste |
| `i-eye` / `i-ban` / `i-info` | `eye` / `nosign` / `info.circle` | row actions |
| `i-folder` `i-laptop` `i-phone` | `folder` `laptopcomputer` `iphone` | folders, devices |
| `i-sync` | `arrow.triangle.2.circlepath` | sync busy |
| `i-bolt` / `i-shield` / `i-sliders` / `i-sparkle` | `bolt.fill` / `checkmark.shield` / `slider.horizontal.3` / `sparkles` | misc |

## Surfaces

### Menu bar
**Mockup:** `menubar.html` · **Owns it today:** `MenuBar/MenuBarController.swift` (`NSStatusItem`, dynamic `NSMenu`, `ClosureMenuItem`, `Action` enum, `updateState(itemCount:paused:syncStatus:)`). **Status:** SHIPPED (menu); icon states PLANNED.

**Recommended:** variant **A — classic `NSMenu`**. It is the native, predictable surface and already exists. B (rich popover) and C (inline-search) are documented as future power-user options but are a larger lift (a popover `NSWindow` + embedded SwiftUI) and duplicate the ⌥⌘V panel.

**Build:**
- Menu content already matches the mockup. Add SF Symbol images to the items (`NSMenuItem.image`) for parity with the mockup's leading icons.
- **Screenshot auto-capture switch (ui-16):** a toggle row under the popover quick row, bound to `AppSettings.screenshotAutoCaptureEnabled`; the flip writes through the settings publish → persist → live `ScreenshotWatcher` path. Lives in the shipped rich popover (`MenuBar/MenuBarPopoverContent.swift`), not the NSMenu.
- **Icon states (PLANNED):** today the icon is a static `doc.on.clipboard`. Drive `NSStatusItem.button.image` from `updateState`: idle, a brief capture pulse (~150 ms badge), a `lock` overlay when idle-locked, an `arrow.triangle.2.circlepath` overlay while sync pushes. Compose with SF Symbol configurations or layered template images.

**APIs / Symbols:** `NSStatusItem`, `NSMenu`, `NSImage(systemSymbolName:)`. Keep `ClosureMenuItem` (avoids selector targets).

### History panel — the core surface
**Mockup:** `panel.html` (4 block switchers), `panel-search.html`, `panel-preview.html`. **Owns it today:** `Panel/PanelWindow.swift` (borderless `NSPanel`, `.floating`, `.nonactivatingPanel`, `sharingType = .none`, 520×560), `Panel/HistoryPanelView.swift`, `Panel/HistoryPanelViewModel.swift`, `Panel/HistoryRowView.swift`. **Status:** SHIPPED (single-column); the four recommended changes below are PARTIAL/PLANNED.

The four block picks:

| Block | Pick | Build delta |
|---|---|---|
| **Layout** | **B · master-detail** | New. Today the panel is single-column. Add a trailing detail pane bound to `selectedID`; widen the panel to ~720 when the pane is shown. Keep single-column (A) as a narrow-screen fallback. |
| **Row density** | **B · comfortable** | Matches the shipped two-line `HistoryRowView`. Add a density preference later (compact/rich) but ship comfortable. |
| **Type indicator** | **B · icon chip** | `HistoryRowView` already renders a color-coded SF Symbol; wrap it in a 28pt rounded gradient chip (the `.tchip` look). Keep the existing `PrimaryType` color map. |
| **Category filter** | **A · pills** | SHIPPED (`Components/CategoryPill.swift`, `CategoryFilter` {all,text,link,image,code,credential}). No change; sidebar (C) only if master-detail grows a left rail. |

**Other panel work surfaced by the mockups:**
- **Pinned section (PLANNED):** group pinned rows under a collapsible header instead of the inline `pin.fill` tag.
- **Empty + no-results states (PLANNED):** `panel-search.html` shows both. Add to `HistoryPanelView` when `rows.isEmpty`.
- **Footer:** contextual key hints + a quiet right-aligned status line (`itemCount` · bytes · sync). The VM already exposes `cloudStatusText` and `totalBytesPretty`.
- **Preview pane content** (`panel-preview.html`): bind to the selected `HistoryRow`; show the decrypted body (blocked on the v0.2 `preview` decryption TODO — `HistoryRow.preview` is empty today), formats, source, captured time, and TTL. Image items show a thumbnail with an "EXIF stripped on capture" note.

**APIs / Symbols:** `NSPanel` + `sharingType = .none` (shipped), `NSVisualEffectView` for vibrancy, `NSHostingView`. Search is `Combine` `CombineLatest($searchText.debounce(120ms), $activeFilter)` → `HistoryQuery.recent(limit:filter:search:)`. Match highlighting (`.hl`) needs `AttributedString` ranges; FTS5 + content search is PLANNED (see [[design]] §0.5).

### Fast-access optimizations
**Mockup:** `panel-optimized.html`. **Status:** PLANNED (UX proposal). These tune the shipped panel for the high-frequency path (open → grab a top clip → paste) without new surfaces.

Design rule: surface only the top of the usage curve, bury the rest behind `⌘.`. The placement is fixed in the mockup's two-column table.

| Optimization | Build | Notes |
|---|---|---|
| **Quick-paste numbers** | Draw a `1`-`9` index on the first nine rows (`.qnum`); bind `⌘1`-`⌘9` (and bare `1`-`9` when search is empty) to paste that row. | Highest-value change. Keyboard handler in `HistoryPanelView`; `KeyboardShortcuts` not needed (local key monitor while panel is key). |
| **Minimal chrome** | Replace the always-on `CategoryPill` row with a filter control inside the search header; collapse the footer to one contextual line + `⌘.` more. | Pills move into a `Menu`/popover bound to `activeFilter`. Frees ~2 rows of vertical space. |
| **Inline row actions** | On the selected/hovered row, reveal Paste · Pin · Delete (`.row-actions`); everything else in the `⌘.` menu. | Mouse parity for the three actions worth a click; pair with the context menu below. |
| **Pinned section** | Group pinned rows under a small `Pinned` header above `Recent`; number top-to-bottom across both. | Pinned are the highest-reuse clips; keep them one glance away. |
| **Quick strip (optional mode)** | A compact horizontal last-N bar (`.strip`) as an alternate ultra-minimal open mode. | Lower priority; a distinct window mode, not the default. |

**Progressive disclosure:** the panel opens single-column and minimal; it widens into the master-detail preview (panel layout B) only when the user searches or presses Space. Default fast, rich on demand. This reconciles the "master-detail" pick with "minimalism": same panel, two states.

### Row action menu
**Mockup:** `row-actions.html`. **Owns it today:** none — the panel has only `.onTapGesture` select. **Status:** PLANNED.

**Build:** a SwiftUI `.contextMenu` (right-click / ⌃click) and a `⌘.` handler on the focused row. Items: Paste ↩, Paste as plain text ⌥↩, Copy (no paste), Pin ⌘P, Add tag, Set TTL, Move to Secure, Edit before paste ⌘E, Save to file, Open URL ⌘↩, Never capture from <app>, Show details, Delete ⌫. Each maps to a VM intent; several (pin, delete, paste-as-text) are also the footer key handlers that need wiring. **Move to Secure** (feature-14 / ui-17) reclassifies the row to `PrimaryType.credential` in place: a new `ClipStore.setPrimaryType` write plus a `moveToSecure` VM intent (the `onPin` closure pattern), masking via the existing `maskedDisplay` gate, the credential category TTL recomputed from now, and `activeFilter` switched to `.credential` when it isn't already All/Secrets. It is also an inline shield button in `HistoryRowView`, hidden on rows that are already secret.

### Masked recording mode
**Mockup:** `masked-mode.html`. **Owns it today:** `Security/ScreenRecordingDetector.swift` (built, exposes `isRecording`), but `HistoryPanelViewModel.isMaskedForRecording` is hardcoded `false`. **Status:** PLANNED (detector exists, not wired).

**Build:** observe the detector → set `isMaskedForRecording`. `HistoryRowView` already renders `.redacted` blocks when `isMasked || row.redacted`. Add the warning banner (`exclamationmark.triangle.fill`) and a "Touch ID to reveal an item" footer. Subscribe to `SCStream` / `CGDisplayStream` lifecycle ([[design]] §6.5). Independent of `sharingType = .none` (the panel never appears in a recording; this protects deliberate screen-sharing).

### Credential reveal
**Mockup:** `credential-reveal.html`. **Owns it today:** `HistoryRowView.swift` renders masked `.dots` / `▓`. **Status:** PARTIAL — masking renders; `⌘R` reveal + Touch ID gate not wired.

**Build:** `⌘R` on a credential row → `LAContext.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics)` → inline reveal sheet (the `.reveal-sheet`) → show plaintext until the panel closes. Gate behind `AppSettings.requireTouchIDForCredentials` (already in the model).

**APIs:** `LocalAuthentication` (`LAContext`), respect the per-item TTL countdown (`timer`).

### Lock screen
**Mockup:** `lock.html`. **Owns it today:** `lockNow()` only hides the panel. **Status:** PLANNED.

**Build:** when `AppSettings.requireTouchIDOnOpen` is set, open the panel into a locked state (the `.lock` layout): Touch ID tile + password fallback. On success, decrypt and render. `lockNow()` must also wipe in-memory plaintext + the FTS index ([[design]] §6.4). Panic hotkey `⌃⌥⌘L`.

### Onboarding
**Mockup:** `onboarding.html` (card + step switchers). **Owns it today:** `Onboarding/OnboardingView.swift`, `OnboardingViewModel`, `OnboardingStep` {welcome, pasteboardPermission, accessibilityPermission, syncOptIn}. **Status:** SHIPPED (4 steps, step dots, mandatory pasteboard / skippable accessibility).

**Recommended:** card layout **B — hero illustration + content**. The four steps and their copy already exist; the change is visual: a gradient hero tile per step (`.onb-hero`), left-aligned body, the bullet list on Welcome. Keep the existing primary/secondary button placement and `AccessibilityPermission.prompt()` flow.

### Settings
**Mockup:** `settings.html` (nav + per-tab switchers). **Owns it today:** `Settings/SettingsView.swift` — a `TabView` with `GeneralTab` / `CaptureTab` / `SecurityTab` / `SyncTab` / `KeyboardTab`, bound to `AppSettings`; `Settings/WatchedFoldersList.swift`. **Status:** SHIPPED (content); nav is currently a `TabView`.

**Recommended:** nav **B — sidebar** (the macOS 15 System Settings idiom). Reuse all five tab bodies as-is; replace the `TabView` chrome with a `NavigationSplitView` (sidebar list + detail). Each section body should be a `Form` with `.formStyle(.grouped)` so the `.group` / `.frow` look comes for free.

**Per-tab notes (content already wired to `AppSettings`):**
- **General:** startup toggles are disabled (`.constant`) today; auto-paste radio + Accessibility status row (`AccessibilityPermission.isGranted`).
- **Capture:** `maxItems` slider (25-5000), `maxImageBytes` picker, screenshot folder-watch (`WatchedFoldersList` + `FolderAccess`), `deniedBundleIDs` list.
- **Security:** `idleLockSeconds`, the three Touch-ID/mask toggles, panic hotkey, per-`PrimaryType` `categoryTTLs` via `TTLOption`. Note: the Touch-ID/mask toggles render but are not yet enforced (see Lock / Masked sections).
- **Sync:** `syncEnabled`, device list, `syncedCategories` checkboxes, passphrase. Note: `CloudSyncService` is a no-op placeholder.
- **Keyboard:** read-only reference today; rebinding (`Record new…`) + system-wide hotkey are PLANNED (`KeyboardShortcuts` declared, unused).

## Recommended variants — summary

| Surface | Block | Pick |
|---|---|---|
| Menu bar | Menu style | A · classic NSMenu |
| Panel | Layout | B · master-detail |
| Panel | Row density | B · comfortable |
| Panel | Type indicator | B · icon chip |
| Panel | Category filter | A · pills |
| Panel | Row secure action | shield · Move to Secure (inline) |
| Menu bar | Capture toggle | switch row · screenshot auto-capture |
| Settings | Navigation | B · sidebar |
| Onboarding | Card layout | B · hero + content |

## Net-new component inventory

Reusable SwiftUI views to add (keep them small and single-purpose, no capture/storage logic):

| Component | For | New / change |
|---|---|---|
| `TypeChip` | row type indicator | wrap existing SF Symbol in a gradient rounded square |
| `DetailPane` | master-detail preview | new; binds to selected `HistoryRow` |
| `PinnedSection` | grouped pinned rows | new |
| `EmptyStateView` | empty / no-results | new |
| `RowContextMenu` | row actions | new `.contextMenu` + intents |
| Move-to-Secure path | reclassify row → Secrets | new `ClipStore.setPrimaryType` + VM `moveToSecure` intent + inline shield in `HistoryRowView` |
| Popover capture switch | screenshot toggle in quick row | switch in `MenuBarPopoverContent`, bound to `screenshotAutoCaptureEnabled` |
| `MaskedBanner` | recording mode | new; wire `ScreenRecordingDetector` |
| `RevealSheet` | credential reveal | new; `LAContext` |
| `LockView` | locked panel | new |
| Settings `NavigationSplitView` shell | sidebar nav | replace `TabView` chrome, keep tab bodies |

## Panel component hierarchy (target)

```mermaid
flowchart TD
    PanelWindow["PanelWindow (NSPanel, sharingType=.none)"] --> Host["NSHostingView"]
    Host --> View["HistoryPanelView"]
    View --> Search["SearchHeader"]
    View --> Filter["CategoryPill row"]
    View --> Split["Master-detail split"]
    Split --> List["Rows (LazyVStack)"]
    Split --> Detail["DetailPane (new)"]
    List --> Pinned["PinnedSection (new)"]
    List --> Row["HistoryRowView → TypeChip"]
    List --> Empty["EmptyStateView (new)"]
    View --> Foot["Footer: key hints + status"]
    Row --> Ctx["RowContextMenu (new)"]
    Row --> Reveal["RevealSheet (new, LAContext)"]
    View --> Mask["MaskedBanner (new)"]
```

## Build order (UI only)

1. `TypeChip` + comfortable rows + **quick-paste numbers** (highest-value, builds straight on the shipped panel).
2. Minimal chrome (filter into the header, one-line footer) + inline row actions + pinned section.
3. Master-detail layout + `DetailPane` as the progressive-disclosure expand (blocked on `preview` decryption for full content; ship metadata first).
4. Settings `NavigationSplitView` sidebar (pure chrome swap, low risk).
5. Onboarding hero visuals.
6. Menu-bar icon states.
7. Row context menu + footer key handlers (pin / delete / paste-as-text).
8. Empty / no-results states + search highlight.
9. Security surfaces — credential reveal (`LAContext`), masked mode (wire `ScreenRecordingDetector`), lock screen. These pair with the non-UI enforcement in [[design]] §6.4 / §6.5.
10. Screenshot auto-capture switch in the popover quick row (ui-16; reuses the shipped setting + popover, low risk).
11. Move to Secure — reclassify-in-place core (feature-14) + inline shield action and Secrets-filter follow (ui-17).

---
*Generated: 2026-06-07*
*Based: docs/ui/ mockups, Sources/CopyNestUI/ source map, docs/ui-design.md, docs/design.md*
*Prompt: Write a tech spec mapping the CopyNest HTML UI mockups to the SwiftUI/AppKit implementation.*
