# Screen-capture exclusion: the ScreenCaptureExclusion choke point (fix-22)
#copynest/screen-capture #arch

> [[ui-settings-arch]]: the Permissions pane lists screen-capture exclusion among the "always-on guarantees" this doc backs

**Big docs**:

> [[design]]: §6.5 Screen-Capture / Screen-Recording Protection (layer 1: `sharingType`), the debug-only opt-in this doc's policy source implements
> [[feature-implementation]]: the panel screen-capture opt-out build-sheet row

Every window that can show clipboard content -- the history panel and the menu-bar
popover today, any future one tomorrow -- must be excluded from screen capture
(CLAUDE.md §6). Before fix-22, the panel and the popover each set `sharingType`
inline, and the popover only did so in `popoverDidShow`, one frame after its window
was already on screen. `ScreenCaptureExclusion` (`CopyNestUI/Security`) is the single
place every capture-protected window now derives that decision from, applied as
early as each window's lifecycle allows.

## Links
**Internal**:

- Sources/CopyNestUI/Security/ScreenCaptureExclusion.swift
- Sources/CopyNestCore/Security/ScreenCapturePolicy.swift (the policy this doc's choke point reads; full debug-opt-in detail lives in [[design]] §6.5)
- Sources/CopyNestUI/Panel/PanelWindow.swift (`init`)
- Sources/CopyNestUI/MenuBar/MenuBarController.swift (`makeContentController`, `ScreenCaptureExcludedHostingController`, `popoverDidShow`)
- Tests/CopyNestUITests/PopoverCaptureExclusionTests.swift
- docs/plan/fix-22-low-priority-hardening.md (audit item 4, done-criteria)

## The choke point

```swift
public enum ScreenCaptureExclusion {
    public static var sharingType: NSWindow.SharingType {
        ScreenCapturePolicy.allowsCaptureOfProtectedWindows ? .readOnly : .none
    }

    public static func apply(to window: NSWindow) {
        window.sharingType = sharingType
    }
}
```

`ScreenCaptureExclusion` never hard-codes `.none`; it always reads
`ScreenCapturePolicy.allowsCaptureOfProtectedWindows` (`CopyNestCore`), which is
`false` unconditionally in release and only `#if DEBUG` opt-in-able (launch flag,
env var, or a `UserDefaults` key) for the `copynest-ui-automation` skill. A call
site that instead wrote `window.sharingType = .none` directly would silently drop
the debug opt-in for that one window, so `apply(to:)` is the only sanctioned way to
set `sharingType` on a capture-protected window.

## Two routing points, one policy

```mermaid
flowchart TD
    subgraph Panel["PanelWindow.init"]
        direction TB
        PInit["NSPanel super.init\n(window exists immediately)"]
        PApply["ScreenCaptureExclusion.apply(to: self)"]
        PInit --> PApply
    end

    subgraph Popover["MenuBarController popover"]
        direction TB
        Make["makeContentController()"] --> Host["ScreenCaptureExcludedHostingController\n(NSHostingController subclass)"]
        Host --> Will["viewWillAppear()\n(earliest point view.window exists)"]
        Will --> HApply["ScreenCaptureExclusion.apply(to: window)"]
        HApply --> Show["popover.show(...)\n(window now on screen)"]
        Show --> Did["popoverDidShow notification"]
        Did --> DApply["ScreenCaptureExclusion.apply(to: window)\n(backstop, redundant)"]
    end

    Policy["ScreenCapturePolicy.allowsCaptureOfProtectedWindows\n(release: always false)"] -.-> PApply
    Policy -.-> HApply
    Policy -.-> DApply
```

**`PanelWindow`.** An `NSPanel` has a backing window the instant `super.init`
returns, so `PanelWindow.init` calls `ScreenCaptureExclusion.apply(to: self)`
directly -- there is no earlier point to move it to.

**The popover.** A plain `NSHostingController`'s `view.window` is nil until AppKit
actually attaches the view to a window, which historically only happened by the
time `popoverDidShow` fired -- one frame after `NSPopover` had already put the
window on screen. `ScreenCaptureExcludedHostingController` (a private
`NSHostingController<Content>` subclass, generic over `Content: View` so it can
host `MenuBarPopoverContent` without a type-erased root view) overrides
`viewWillAppear()` and applies the exclusion there instead: the earliest point
`view.window` is reachable, ahead of the window becoming visible.
`popoverDidShow` still calls `apply(to:)` too, belt-and-suspenders -- a second
application of the same policy-derived value is harmless, and it stays as a
backstop for any future content-controller path that doesn't route through the
hosting-controller subclass.

## What's unit-pinned versus manual-verify

The AppKit timing claim itself -- that `viewWillAppear` truly fires before the
popover's window is capturable, for a real `NSStatusItem`-backed popover -- is not
reachable from a headless unit test (there is no live status item to drive). What
`PopoverCaptureExclusionTests.swift` pins instead is the **policy routing**: the
mapping (`allowsCaptureOfProtectedWindows ? .readOnly : .none`) is never a
hard-coded literal, `apply(to:)` sets exactly that value on any window handed to
it, and the `#if DEBUG` opt-in flips `sharingType` both ways while the `#else` arm
locks a release build to `.none` even with the opt-in flag set. The earliest-point
timing itself is verified manually in the signed app, per this plan's done
criteria.

## Security invariants

- **No call site may hard-code `.none`.** `ScreenCaptureExclusion.apply(to:)` is the
  only sanctioned way to set `sharingType` on a capture-protected window; a literal
  `.none` at a call site would silently disable the debug automation opt-in for
  that one window. SECURITY PIN: `testSharingTypeRoutesThroughScreenCapturePolicy`.
- **Release is hard-wired, no escape hatch.** `ScreenCapturePolicy
  .allowsCaptureOfProtectedWindows` compiles to `false` outside `#if DEBUG`; a
  release build's `sharingType` is always `.none` regardless of any launch flag,
  env var, or `UserDefaults` key. SECURITY PIN:
  `testDebugOptInFlipsSharingTypeElseReleaseStaysProtected` (`#else` arm).
  Ties back to [[design]] §6.5, which documents the flags themselves.
- **A new capture-protected window path must route through `ScreenCaptureExclusion`**
  (`CopyNestUI`), never a hand-inlined `sharingType` literal -- the one-line rule
  CLAUDE.md §6 and [[design]] §6.5 both state.

## Tests

| Test file | Pins |
|---|---|
| `PopoverCaptureExclusionTests.swift` | `sharingType`/`apply(to:)` follow `ScreenCapturePolicy`, never a hard-coded `.none`; the `#if DEBUG` opt-in flips both ways, the `#else` arm pins release to `.none` even with the flag set |

---
*Generated: 2026-07-25*
*Based: Sources/CopyNestUI/Security/ScreenCaptureExclusion.swift, Sources/CopyNestCore/Security/ScreenCapturePolicy.swift, Sources/CopyNestUI/Panel/PanelWindow.swift, Sources/CopyNestUI/MenuBar/MenuBarController.swift, docs/plan/fix-22-low-priority-hardening.md, Tests/CopyNestUITests/PopoverCaptureExclusionTests.swift*
*Prompt: Create the screen-capture-exclusion-arch component doc (fix-22 audit item 4, docs step): the ScreenCaptureExclusion choke point, the two routing points (PanelWindow.init's immediate apply, and the popover's ScreenCaptureExcludedHostingController.viewWillAppear application ahead of popoverDidShow's redundant backstop), what's unit-pinned versus manual-verify for the AppKit timing claim, and the security invariants + tests.*
