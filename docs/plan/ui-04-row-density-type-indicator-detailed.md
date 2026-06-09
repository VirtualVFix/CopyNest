# UI 04 · Row density + type indicator — detailed implementation plan

**Track:** UI  **Order:** 4  **Status:** Done (2026-06-09)  **Depends on:** ui-01 (view settings)
**Companion to:** `docs/plan/ui-04-row-density-type-indicator.md` (scope + done-criteria)

This is the implementation-ready plan. It names the exact files, the per-density
numbers, the bar geometry, and the testable helpers so the build can happen with
no guesswork. The change is **display-only**: no new reads, no decrypt, no
entitlements, nothing leaves the device. The data already on a `HistoryRow` is
re-laid; the mask gate that keeps secrets off-screen stays exactly where it is.

## Overview

ui-01 already added `settings.rowDensity` (`{compact, comfortable, rich}`,
default `.comfortable`) and `settings.typeIndicator` (`{chip, bar}`, default
`.chip`) to `AppSettings` (`Sources/CopyNestCore/Models/Settings.swift:169-177`),
persisted and synced, and wired `rowDensity` to **row vertical padding only** via
a `private extension RowDensity { var verticalPadding }` in
`HistoryRowView.swift:139-150`. The panel reads `settings.rowDensity` reactively
(`HistoryPanelView.rowList`, `HistoryPanelView.swift:155-161`). The picker for
both fields is live in `ViewSettingsControls`
(`Sources/CopyNestUI/Settings/SettingsView.swift:49-63`), but the type-indicator
control is still inside the `.disabled(true)` group because the bar variant
doesn't render yet. **Do not re-add any of those fields or settings controls.**

ui-04 does three things, all inside `CopyNestUI`:

1. Turn the single `verticalPadding` density knob into a **full per-mode metrics
   model** (padding, preview font size, line limit, type-slot size, single-line
   flag) and apply every value in `HistoryRowView`.
2. Add the **color-bar** type indicator as an alternative leading element, reading
   the **same** per-`PrimaryType` color the chip uses. Extract that color map into
   one shared place so chip and bar can never drift.
3. Thread `settings.typeIndicator` from `HistoryPanelView` into `HistoryRowView`
   the way `density` is already threaded, and remove the `.disabled(true)` wrap
   around the **Type indicator** picker in `ViewSettingsControls` so the user can
   actually flip it.

Two facts shape the design:

- **Testability is the binding constraint.** SwiftUI `View` bodies don't unit-test
  well. So the per-mode numbers and the color map are pulled **out** of the view
  body into plain Swift the tests reach via `@testable import CopyNestUI`. The view
  becomes a thin consumer of those values. Tests assert the metrics differ
  correctly across modes and that all 8 `PrimaryType` cases resolve to a color from
  one source.
- **The mask gate is load-bearing and must not move.** `HistoryRowView.content`
  (`HistoryRowView.swift:69-82`) renders `▓` blocks when
  `isMasked || row.redacted || row.primaryType == .credential`, never the preview
  text. Every new layout and the color bar sit *around* that gate; none of them
  reads or renders `row.preview` on a masked row. A credential row in any density
  and either indicator mode still masks. (feature-01 already guarantees a credential
  row's `preview` is `""`; the gate is the second line of defense and stays.)

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestUI/Panel/RowAppearance.swift` **(new)** | Home for the two extracted helpers: `RowDensityMetrics` (per-mode numbers) and the shared `PrimaryType` color map. Small, no UI views, internal access so tests reach it. |
| `Sources/CopyNestUI/Panel/HistoryRowView.swift` | Add a `typeIndicator` property; replace the local `RowDensity.verticalPadding` extension and the `PrimaryType.iconColor`/`iconName` extensions with reads from `RowAppearance.swift`; apply the full metrics (font, line limit, slot size) in the body; add the leading color-bar element gated on `typeIndicator == .bar`. |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | Pass `typeIndicator: viewModel.settings.typeIndicator` into `HistoryRowView` in `rowList`, alongside the existing `density:`. |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Move the **Type indicator** `Picker` out of the `.disabled(true)` group in `ViewSettingsControls` so it's usable (it now drives a real render). Leave the still-unshipped toggles disabled. |
| `Tests/CopyNestUITests/RowAppearanceTests.swift` **(new)** | Unit tests for `RowDensityMetrics` and the color map. |

**Why a new `RowAppearance.swift` and not `CategoryPill.swift`.** The light plan
points at `Components/CategoryPill.swift` as the color-map home, but that file has
**no** per-`PrimaryType` color today (`CategoryPill.swift:1-37` colors by
selection state, not by type). The real color map is the `PrimaryType.iconColor`
private extension in `HistoryRowView.swift:165-174`. Both the chip and the bar live
in the row, and both the metrics and the color map need to be `internal` (not
`private`) so the UI test target can reach them. A small dedicated file under
`Panel/` keeps `HistoryRowView` focused on the view body and gives the tests a
clean, view-free import surface. Putting `internal` helpers as members of the
`View` struct works too, but a separate file reads better and matches how
`ByteSizeFormat` already lives as a sibling `enum` in the row file.

## The density-metrics design

Extract the numbers into one value type. `comfortable` reproduces today's look
byte-for-byte (vertical padding `10`, preview font `13`, `lineLimit(2)` — the
current values at `HistoryRowView.swift:32,78,79` and `verticalPadding` case
`.comfortable: 10` at line 147), so the default panel is visually unchanged.

```swift
// Sources/CopyNestUI/Panel/RowAppearance.swift
import CopyNestCore
import CoreGraphics

/// Per-density layout numbers, pulled out of the SwiftUI body so they are unit-testable.
/// `comfortable` is the shipped look and must not change.
struct RowDensityMetrics: Equatable {
    let verticalPadding: CGFloat
    let previewFontSize: CGFloat
    let previewLineLimit: Int
    let typeSlotSize: CGFloat   // square side of the leading type icon / bar height anchor
    let isSingleLine: Bool      // compact collapses to one line (metadata trails the preview)

    static func forDensity(_ density: RowDensity) -> RowDensityMetrics {
        switch density {
        case .compact:
            return RowDensityMetrics(
                verticalPadding: 5, previewFontSize: 12, previewLineLimit: 1,
                typeSlotSize: 16, isSingleLine: true
            )
        case .comfortable:
            return RowDensityMetrics(
                verticalPadding: 10, previewFontSize: 13, previewLineLimit: 2,
                typeSlotSize: 18, isSingleLine: false
            )
        case .rich:
            return RowDensityMetrics(
                verticalPadding: 16, previewFontSize: 15, previewLineLimit: 3,
                typeSlotSize: 24, isSingleLine: false
            )
        }
    }
}
```

| Mode | vertical padding | preview font | line limit | type slot | layout |
|---|---|---|---|---|---|
| `compact` | 5 | 12 | 1 | 16 | one line: preview + metadata share the row, metadata trails or sits smaller |
| `comfortable` *(default, unchanged)* | 10 | 13 | 2 | 18 | two lines: preview over metadata (today's look) |
| `rich` | 16 | 15 | 3 | 24 | two lines, larger type, more breathing room, bigger leading slot |

Notes on each mode's body wiring in `HistoryRowView`:

- **`verticalPadding`** replaces the literal at `HistoryRowView.swift:32`
  (`.padding(.vertical, density.verticalPadding)` → `.padding(.vertical,
  metrics.verticalPadding)`).
- **`previewFontSize`** replaces the `13` in the non-masked `Text` at line 78
  (`.font(.system(size: metrics.previewFontSize))`). The **masked** glyph `Text`
  (line 74) keeps its own `13` monospaced font; scaling the mask bar with density
  is optional polish, not required, and leaving it fixed avoids touching the
  security-sensitive branch.
- **`previewLineLimit`** replaces the literal `2` at line 79
  (`.lineLimit(metrics.previewLineLimit)`).
- **`typeSlotSize`** drives the type-icon `.font(.system(size:))` and the
  leading-slot `.frame(width:)` in `typeIcon` (today fixed `14`/`18` at
  `HistoryRowView.swift:65-66`), and the **bar height anchor** (see below). The
  pinned-icon double-width (`row.pinned ? 36 : 18`) stays proportional: use
  `metrics.typeSlotSize * 2` for the pinned case.
- **`isSingleLine`** controls whether the metadata sits **below** the preview
  (`comfortable`/`rich`, the current `VStack`) or **after** it on the same line
  (`compact`). Concretely: in `compact`, keep the `VStack` but the metadata font
  shrinks and the preview is `lineLimit(1)`; if a true single-line row is wanted,
  wrap content+metadata in an `HStack` when `metrics.isSingleLine`. The minimum
  required for the done-criterion is `lineLimit == 1` and tighter padding; the
  same-line metadata is a layout refinement the implementer can land in the same
  pass. Keep it simple: `lineLimit(1)` + reduced padding satisfies "one-line row".

**Reserved-slot rule (do not break ui-02 alignment).** The quick-number badge
(`quickNumberBadge`, `HistoryRowView.swift:42-54`) reserves a fixed `15×15` slot
even when `nil` so icons stay aligned down the list. Density may scale the type
slot but the quick-number badge slot stays fixed so the 1-9 column doesn't jitter
between rows; only the type-icon/bar column scales with `typeSlotSize`.

## The type-indicator design

### Shared color map (single source for chip and bar)

Move the existing color map verbatim into `RowAppearance.swift` and make it
`internal` so tests can read it. Keep `iconName` next to it (it's the chip's
symbol and belongs with the type's appearance):

```swift
// Sources/CopyNestUI/Panel/RowAppearance.swift  (same file)
import SwiftUI

extension PrimaryType {
    /// The one per-type color. The icon chip and the color bar BOTH read this, so the
    /// bar can never drift from the chip (ui-04 done-criterion).
    var indicatorColor: Color {
        switch self {
        case .credential: return .red
        case .link: return .blue
        case .code: return .purple
        case .image: return .pink
        case .color: return .indigo
        default: return .secondary
        }
    }

    var iconName: String {
        switch self {
        case .text: return "text.alignleft"
        case .link: return "link"
        case .image: return "photo"
        case .file: return "doc"
        case .color: return "paintpalette"
        case .code: return "chevron.left.forwardslash.chevron.right"
        case .credential: return "lock.fill"
        case .other: return "doc.text"
        }
    }
}
```

Then **delete** the `private extension PrimaryType { iconName / iconColor }` block
at `HistoryRowView.swift:152-175` and the `private extension RowDensity` block at
`151-150`, and update `typeIcon` to read `row.primaryType.indicatorColor`. The
rename `iconColor → indicatorColor` makes the shared intent explicit (it's no
longer only the icon's color); update the one call site at
`HistoryRowView.swift:63`.

### The bar variant

When `typeIndicator == .bar`, render a leading vertical color bar **instead of**
the SF Symbol chip, filled with `row.primaryType.indicatorColor`.

- **Geometry:** width `3pt`, full row height (`.frame(maxHeight: .infinity)` inside
  the top-level `HStack`, which is `alignment: .top`; use a `Capsule` or
  `RoundedRectangle(cornerRadius: 1.5)` so the ends are soft), inset to the same
  leading column the icon occupies. Reserve the same `metrics.typeSlotSize` column
  width so rows stay aligned whether they show a chip or a bar, and so switching the
  setting doesn't shift the preview text horizontally.
- **Placement vs the existing accent rectangle.** The row already has a `3pt`
  selection accent `Rectangle` as the **first** HStack child
  (`selectionIndicator`, `HistoryRowView.swift:21,36-40`), filled
  `Color.accentColor` when selected and `.clear` otherwise. The type bar is a
  **separate** element living in the type-icon slot (3rd child, after the
  quick-number badge), so on a selected row you see: `[accent ▌][ 1 ][ ║ ]preview`.
  The two never overlap; the selection accent stays the accent color, the type bar
  stays the per-type color. This keeps selection and type as independent signals,
  matching the mockup's separate `▌` selection marker and `[T]` type tag
  (`ui-design.md:193`, §6.1).
- **Icon in bar mode — decision.** In `bar` mode, **drop the colored SF Symbol and
  show the bar alone** (the bar carries the type signal via color; the pin marker
  is the exception). Rationale: the mockup's row design treats the type indicator as
  *one* leading element (`[T]`/`[L]`/`[S]`, `ui-design.md:219`), not an icon plus a
  bar; showing both is visually noisy and redundant. The **pinned** state still
  needs its own affordance, so in `bar` mode keep the small `pin.fill` (orange)
  marker but render it in the slot ahead of / above the bar rather than the type
  glyph. See "Risks / open questions" for the alternative.

```swift
// in HistoryRowView, replacing `typeIcon` with an indicator that branches on mode
@ViewBuilder private var typeIndicatorView: some View {
    switch typeIndicator {
    case .chip:
        typeIconChip                       // today's colored SF Symbol, font/frame from metrics
    case .bar:
        HStack(spacing: 4) {
            if row.pinned {
                Image(systemName: "pin.fill").foregroundStyle(.orange)
                    .font(.system(size: metrics.typeSlotSize * 0.7))
            }
            Capsule()
                .fill(row.primaryType.indicatorColor)
                .frame(width: 3)
                .frame(maxHeight: .infinity)
        }
        .frame(width: row.pinned ? metrics.typeSlotSize * 2 : metrics.typeSlotSize,
               alignment: .leading)
    }
}
```

Both branches read `row.primaryType.indicatorColor`, so the bar's color and the
chip's color come from the identical source. That is the testable invariant.

### Threading the setting into the row

`HistoryRowView` gains a property mirroring `density`:

```swift
var density: RowDensity = .comfortable
var typeIndicator: TypeIndicator = .chip
```

and `HistoryPanelView.rowList` passes it (`HistoryPanelView.swift:155-161`):

```swift
HistoryRowView(
    row: row,
    isSelected: viewModel.selectedID == row.id,
    isMasked: viewModel.isMaskedForRecording,
    density: viewModel.settings.rowDensity,
    typeIndicator: viewModel.settings.typeIndicator,
    quickNumber: index < 9 ? index + 1 : nil
)
```

Live re-render is already free: the row reads `viewModel.settings`, `viewModel`
is `@ObservedObject`, and `settings` is `@Published`. Flipping either field in the
popover or the View tab re-renders the open panel with no extra plumbing (ui-01
proved this for `rowDensity`).

### Settings control

In `ViewSettingsControls` (`SettingsView.swift:54-64`), pull the **Type
indicator** `Picker` out of the `.disabled(true)` `Group` so it's interactive.
Leave `previewPaneEnabled`, `inlineActions`, `quickStripMode`, `pasteOnSelect`
disabled (their features haven't shipped). Update the inline comment at
`SettingsView.swift:44-48` to drop "type-indicator bar → ui-04" from the
not-yet-wired list.

## Security invariants (display-only change, stated explicitly)

- **Mask gate unchanged and unbypassed.** `HistoryRowView.content`
  (`HistoryRowView.swift:69-82`) keeps masking on
  `isMasked || row.redacted || row.primaryType == .credential`. The new metrics
  only change the **font size and line limit of the non-masked `Text`**; the masked
  branch is untouched. The color bar reads `row.primaryType` and a fixed color — it
  never reads `row.preview`, so it cannot leak content for a masked row. A
  credential row in `compact`/`comfortable`/`rich` and in `chip`/`bar` still renders
  `▓` and (for `bar`) a red bar, which is the correct, content-free signal.
- **No image-thumbnail loading. `rich` does NOT show image bytes.** The light plan
  says "rich with larger thumbnails", but `HistoryRowView` has only the text
  `preview` string and no blob-loading path; the row never opens an image payload.
  Decrypting/reading image bytes for a thumbnail would be a **new read/decrypt
  surface**, which feature-01 explicitly avoids for previews. In `rich`, "larger"
  means **more padding, larger preview typography, and a bigger leading type-icon
  slot only**. Real image thumbnails belong to the preview pane (ui-05) or a future
  plan and are **out of scope here**. The implementer must not add any blob read,
  `NSImage(contentsOf:)`, or payload decrypt in this change.
- **No new entitlements, no clipboard reads, nothing leaves the device.** This is
  pure view layout over data already on `HistoryRow`.

## Test plan

XCTest (matches the suite; `Tests/CopyNestUITests/HistoryPanelViewModelTests.swift`
uses `@testable import CopyNestUI` / `@testable import CopyNestCore`). The
extracted helpers are plain values, so they test without instantiating a SwiftUI
view. New file `Tests/CopyNestUITests/RowAppearanceTests.swift`, GPL header copied
from `HistoryPanelViewModelTests.swift:1-4`, wrapped in `#if canImport(SwiftUI)`
to match the target's other files.

`RowDensityMetrics` and `indicatorColor` are `internal`, reachable via
`@testable import CopyNestUI`. `Color` equality across two reads of the same enum
is reliable for the **same** `PrimaryType` value (both call sites return the same
`Color` case), so the "chip and bar share the source" assertion is just
`PrimaryType.x.indicatorColor == PrimaryType.x.indicatorColor` plus a code-level
guarantee that both view branches call `indicatorColor`. To make the shared-source
guarantee testable rather than only reviewable, assert the **full mapping** of all
8 cases from the one accessor (below); the view code is then a single call site for
each branch.

### `RowAppearanceTests.swift`

| # | Test | Intent | Assertions |
|---|---|---|---|
| 1 | `testLineLimitsPerDensity` | Density actually changes how much preview shows. | `compact.previewLineLimit == 1`; `comfortable.previewLineLimit == 2`; `rich.previewLineLimit >= 3`. |
| 2 | `testVerticalPaddingMonotonicNonDecreasing` | Denser = tighter, richer = roomier, never inverted. | `compact.verticalPadding <= comfortable.verticalPadding <= rich.verticalPadding`; and `compact < rich` (strictly grows overall). |
| 3 | `testComfortableMatchesShippedLook` | The default is byte-identical to today. | `comfortable.verticalPadding == 10`; `comfortable.previewFontSize == 13`; `comfortable.previewLineLimit == 2`. |
| 4 | `testPreviewFontGrowsWithDensity` | Rich uses larger type; compact no larger than comfortable. | `compact.previewFontSize <= comfortable.previewFontSize < rich.previewFontSize`. |
| 5 | `testTypeSlotGrowsWithDensity` | The leading type slot scales for the bigger rich icon/bar. | `compact.typeSlotSize <= comfortable.typeSlotSize < rich.typeSlotSize`. |
| 6 | `testOnlyCompactIsSingleLine` | Single-line layout is compact-only. | `compact.isSingleLine == true`; `comfortable.isSingleLine == false`; `rich.isSingleLine == false`. |
| 7 | `testAllPrimaryTypesResolveAColor` | Every type has a color (no crash, no missing case). | For each `PrimaryType.allCases`, `$0.indicatorColor` is a value (loop, no force-unwrap); count `== 8`. |
| 8 | `testIndicatorColorIsStablePerType` | The single source returns the same color each call (chip and bar reading it get the same value). | For each `PrimaryType.allCases`, `$0.indicatorColor == $0.indicatorColor`. |
| 9 | `testKnownTypeColorsMatchSpec` | The specific colors didn't silently change (credential stays red, etc.). | `.credential → .red`, `.link → .blue`, `.code → .purple`, `.image → .pink`, `.color → .indigo`, `.text → .secondary`, `.file → .secondary`, `.other → .secondary`. |
| 10 | `testAllPrimaryTypesResolveAnIconName` | The chip symbol map is complete after the move. | For each `PrimaryType.allCases`, `!$0.iconName.isEmpty`; `.credential.iconName == "lock.fill"`. |
| 11 | `testMetricsForDensityCoversAllCases` | `forDensity` is total over the enum (regression guard if a 4th density is added). | For each `RowDensity.allCases`, `RowDensityMetrics.forDensity($0)` returns (loop, no crash); count `== 3`. |

Tests 1, 2, 3, 7, 8 are the required set named in the brief (compact==1 /
comfortable==2 / rich>=3, padding monotonic non-decreasing, comfortable unchanged,
all 8 colors resolve, chip and bar share the source). 4-6, 9-11 round out the
contract and guard against accidental drift.

**On the view itself.** A SwiftUI body has no headless assertion surface, so the
masking-still-works and bar-renders proofs are **live UI** (below), not unit
tests. The unit tests cover the extracted logic the view consumes; keeping the view
a thin consumer is what makes that coverage meaningful.

Run with `swift test` (or `make test`). The suite is currently 80 green
(`PROGRESS.md:253`); this adds ~11 tests in the UI target.

## Done-criteria checklist

Restated from `ui-04-row-density-type-indicator.md` "Done when", each with how
it's verified:

- [ ] **Switching density re-lays the rows live.** `HistoryPanelView` reads
      `settings.rowDensity` reactively (already), and `HistoryRowView` now applies
      the **full** `RowDensityMetrics` (padding, font, line limit, slot), not just
      padding. *Verify:* unit tests 1-6 (metrics differ correctly); **live UI** —
      open the panel, flip Row density in the popover, confirm compact collapses to
      one line and rich grows.
- [ ] **The color-bar option renders with the same per-type colors as the chip.**
      One `indicatorColor` accessor; both the chip branch and the bar branch read
      it. *Verify:* unit tests 7-9 (all 8 resolve, stable, match spec); **live UI**
      — flip Type indicator to "Color bar", confirm a link row shows a blue bar, a
      code row purple, a credential row red, matching the chip colors.
- [ ] **Credential rows stay masked in every mode.** Mask gate unchanged; bar reads
      type+color only, never `preview`. *Verify:* code review of the gate (untouched)
      + the feature-01 credential-masking test still green; **live UI** if a
      credential clip is present (the test history had none, per `PROGRESS.md:278`).
- [ ] **`comfortable` looks unchanged.** `RowDensityMetrics.comfortable` reproduces
      `verticalPadding 10 / font 13 / lineLimit 2`. *Verify:* unit test 3 + a
      before/after screenshot of the default panel.
- [ ] **No new read/decrypt surface; rich adds no image thumbnails.** *Verify:*
      grep the diff for `NSImage`, `contentsOf`, `.open(`, blob/payload reads —
      none added.
- [ ] **Type-indicator picker is usable in Settings + popover.** Picker pulled out
      of the `.disabled(true)` group. *Verify:* live UI — the control is enabled and
      switching it changes the rows.
- [ ] **Helpers reachable from `Tests/CopyNestUITests` via `@testable`.**
      `RowDensityMetrics` and `indicatorColor` are `internal`, not `public`/`private`.
      *Verify:* the new test file compiles and runs.
- [ ] **`swift build` and `swift test` green.**

## Risks / open questions

1. **Bar-mode icon treatment (the one real either/or).** The plan's recommendation
   is **bar-only** (drop the colored SF Symbol in `bar` mode, keep the pin marker).
   The alternative is **bar + neutral icon**: show the bar for color *and* keep the
   SF Symbol in a neutral/secondary tint so the user still gets the symbol shape.
   - *Recommendation:* **bar-only.** The mockup treats the type as one leading
     element, and a colored bar + a colored icon is redundant; a bar + a gray icon
     is two leading glyphs competing for the same column. Bar-only is the cleaner
     read and the lighter row, which suits `compact`. If you (orchestrator) prefer
     keeping the symbol shape for recognizability, say so and I'll render the bar
     plus a `.secondary`-tinted icon instead — it's a one-branch change and the
     color-source invariant (bar reads `indicatorColor`) is unaffected either way.

2. **Compact single-line layout depth.** The done-criterion only requires
   `lineLimit == 1` + tighter padding. A *true* single-line row (metadata trailing
   the preview on the same line via an `HStack`) is a nicer compact look but a
   bigger layout change with truncation trade-offs (long preview vs visible
   metadata). Recommendation: ship `lineLimit(1)` + reduced padding + smaller
   metadata font now (satisfies "one-line row"), and treat same-line metadata as
   optional polish in the same PR if it lands cleanly. Flag if you want the
   same-line form mandated.

3. **`Color` equality in tests.** SwiftUI `Color` is `Equatable`, and two reads of
   the **same** enum case return the same `Color` value, so tests 8-9 are reliable.
   They do **not** compare a `Color` to a raw `NSColor`/RGBA; they compare the
   accessor to itself and to the known semantic case (`.red`, `.blue`, …). If a
   future change makes a color dynamic (e.g. `Color(nsColor:)` from an asset),
   revisit test 9 — but that's not in scope here.

4. **Mask-bar density scaling (minor).** The plan keeps the masked `▓` `Text` at a
   fixed `13pt` monospaced font (doesn't touch the security branch). If you want the
   mask bar to scale with density for visual consistency, it's a one-line addition,
   but I'd keep the security-sensitive branch as static as possible. Defaulting to
   **leave it fixed** unless you say otherwise.

---
*Generated: 2026-06-09*
*Based: docs/plan/ui-04-row-density-type-indicator.md, docs/feature-implementation.md §7, docs/ui-design.md §6.1/§11/§12, docs/plan/PROGRESS.md (ui-01/ui-02/infra-02), CLAUDE.md §5-§7, Sources/CopyNestUI/Panel/{HistoryRowView.swift,HistoryPanelView.swift,HistoryPanelViewModel.swift}, Sources/CopyNestUI/Settings/SettingsView.swift, Sources/CopyNestUI/Components/CategoryPill.swift, Sources/CopyNestCore/Models/{Settings.swift,ClipItem.swift}, Sources/CopyNestCore/Storage/HistoryQuery.swift, Tests/CopyNestUITests/HistoryPanelViewModelTests.swift*
*Prompt: Expand the ui-04 light plan into an implementation-ready plan: density metrics model with concrete numbers, the color-bar indicator sharing the chip's color map, extracted testable helpers, a security-preserving (mask gate + no image read) design, and a unit + live-UI test plan.*
