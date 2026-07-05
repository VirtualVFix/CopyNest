# Fix 24 · Lock button toggles to Unlock when locked

**Track:** Fix  **Order:** 40.6  **Status:** Done* (code shipped 2026-07-05, 830
tests green; Fable review all-clean. The popover quick row was the only Lock
surface (the fallback menu has none). User live pass pending: lock via the
popover button, see it flip to Unlock with the open-lock glyph, click it, land
on the panel auth prompt)  **Depends on:** fix-10 (popover lock model),
feature-05 (lock/unlock flow)

## Why

User live pass after fix-10 (2026-07-05): locking from the menu-bar surface
leaves the Lock button unchanged, and clicking it again does nothing. A locked
app shows a dead control. The button should reflect state: **Lock** when
unlocked (locks immediately, current behavior), **Unlock** when locked, and
clicking Unlock should route the user into the same auth flow the locked
history placeholder uses (open the panel, which auto-prompts), not a second,
popover-local auth path.

## Steps

1. Find every surface with the Lock control: the popover quick-button row and,
   if present, the fallback menu item. The popover model already carries
   `isLocked` (fix-10), so the state is available where the button renders.
2. When `isLocked`, render the control as Unlock (label + SF symbol swap) and
   route its action the same way as the locked placeholder row: the
   open-history route, which opens the panel and triggers the auth prompt
   (`requestUnlock` auto-prompt on a locked panel). No new auth path in the
   popover; the panel stays the single unlock surface.
3. When unlocked, keep the current immediate-lock behavior unchanged.
4. Tests first: the popover model/action-routing layer (headless) pins that the
   locked state renders the Unlock control and dispatches the open-history
   action; the unlocked state renders Lock and dispatches the lock action.
   AppDelegate wiring stays review-verified per the fix-10 pattern.

## Needs

- No new permissions. UI + routing only; no store/crypto path. The security
  posture is unchanged: unlock still happens only through the panel auth gate.

## Find the detail

- `Sources/CopyNestUI/MenuBar/MenuBarPopoverContent.swift` (quick buttons,
  `RecentBlockState`, action enum), `MenuBarController.swift` (fallback menu,
  if it carries a lock item), `Sources/CopyNestApp/AppDelegate.swift`
  (action dispatch, `lockNow`, `openPanel`)
- fix-10 Detail section (locked placeholder routing), feature-05 (unlock flow)
- Tests: `Tests/CopyNestUITests/MenuBarPopoverModelTests.swift`

## Done when

- Locked: the control reads Unlock everywhere it appears and clicking it lands
  the user on the auth prompt via the panel; unlocked: it reads Lock and locks
  immediately; both pinned by model-level tests. `swift build` + `swift test`
  green.
