# Paste delivery: clipboard write and the synthesized ⌘V
#copynest/security #arch

**Related**:

> [[design]]: architecture, security model, and the §4.5 paste flow this doc details
> [[ui-design]]: the panel surfaces (↩ / ⌥↩ / ⌘1-9 / inline button) that funnel into this path
> [[move-to-secure-arch]]: how a row becomes secret-shaped; a secured row pastes concealed through this pipeline
> [[fix-13-capture-single-read-toctou]]: D5, the self-write race close this doc's fix-13 section details

How a picked history row becomes the system clipboard and (optionally) a synthesized
⌘V into the app the user came from. The pipeline is `HistoryQuery.pasteRequest`
(decrypt) → `PasteCoordinator` (write + markers + targeting) → `AutoPaster` (the
keystroke). fix-09 S2 added the one ordering rule this doc exists to pin: the history
panel must be hidden BEFORE the keystroke is posted, or the paste lands in the panel
instead of the target app. fix-13 added a second ordering rule: the poller must know
about a self-write BEFORE it happens, not just after, or a poll tick can land in the
gap and re-capture CopyNest's own paste as a new history row.

## Links
- [nspasteboard.org](http://nspasteboard.org/) (the ConcealedType / source marker conventions)

**Internal**:

- Sources/CopyNestCore/Security/PasteCoordinator.swift
- Sources/CopyNestCore/Security/AutoPaster.swift
- Sources/CopyNestCore/Security/AccessibilityPermission.swift
- Sources/CopyNestCore/Capture/PasteboardPoller.swift (`beginSelfWrite`/`endSelfWrite`, the fix-13 self-write counter)
- Sources/CopyNestApp/AppDelegate.swift (`paste(rowID:)`, the `onBeforeKeystroke` wiring)
- Tests/CopyNestCoreTests/PasteCoordinatorTests.swift
- Tests/CopyNestCoreTests/PasteboardPollerTests.swift

## Key types

| Type | Role |
|------|------|
| `PasteRequest` | The decrypted payload (formats + plain text) plus the `concealed` flag and source bundle id. Built by `HistoryQuery.pasteRequest(for:)`; UI-free. |
| `PasteCoordinator` | `@MainActor`. Registers the self-write with the poller BEFORE the write (`onBeforePasteboardWrite`, fix-13), writes the request to the pasteboard (stamping markers), confirms the written changeCount with the poller (`onPasteboardWrite`), remembers/restores the target app, and drives the keystroke ordering. |
| `PasteboardPoller` | `actor`. Owns `selfWritesInFlight` (fix-13): `beginSelfWrite()` increments it and makes the poll loop refuse to tick at all until it drops back to zero via `endSelfWrite(_:)`, which also records the written changeCount in `skipChangeCounts` so the tick the write eventually produces is recognized and skipped, not re-captured. |
| `AutoPaster` | `sendCommandV()`: checks the Accessibility grant, then posts ⌘V key-down/up via `CGEventPost` to the session HID tap. Returns `AutoPasteResult`. |
| `AccessibilityPermission` | `isGranted` (AXIsProcessTrusted) and the one-shot `prompt()`. |

## The delivery pipeline

```mermaid
flowchart TD
    Pick["User picks a row (↩ / ⌘1-9 / inline button / popover clip)"]
    Gate["HistoryPanelViewModel.deliverGated (Touch ID for secret-shaped rows)"]
    Decrypt["HistoryQuery.pasteRequest: decrypt to PasteRequest"]
    Begin["onBeforePasteboardWrite: poller.beginSelfWrite() -- BEFORE the write (fix-13)"]
    Write["writeToPasteboard: formats + ConcealedType (secrets) + org.nspasteboard.source"]
    Skip["onPasteboardWrite: poller.endSelfWrite(count) -- confirms + closes the window"]
    AutoQ{"auto-paste on?"}
    GrantQ{"Accessibility granted?"}
    Hook["onBeforeKeystroke: app hides the panel (releases key focus)"]
    Activate["restoreActiveApp + 60 ms settle"]
    Key["AutoPaster.sendCommandV -> .posted"]
    Disabled[".disabled: clipboard set, user pastes manually"]
    NotPermitted[".notPermitted: panel STAYS OPEN with the Accessibility hint"]

    Pick --> Gate --> Decrypt --> Begin --> Write --> Skip --> AutoQ
    AutoQ -- no --> Disabled
    AutoQ -- yes --> GrantQ
    GrantQ -- no --> NotPermitted
    GrantQ -- yes --> Hook --> Activate --> Key
```

## The fix-09 S2 ordering rule

The history panel is a nonactivating `NSPanel`: it takes key focus without making
CopyNest the active app. Re-activating the target app is therefore usually a no-op
(the target never stopped being active), so nothing forced the panel to give the
keyboard back, and a ⌘V posted while the panel was still up landed in the panel (the
system "can't do that" beep) instead of the target. The fix is an ordering contract
inside `PasteCoordinator.paste`:

1. Clipboard write and poller skip always happen first, whatever comes next.
2. `.disabled` and `.notPermitted` return before anything hides or activates. The
   grant is checked upfront (not inside the keystroke) exactly so the `.notPermitted`
   panel-stays-open-with-hint behavior survives.
3. `onBeforeKeystroke` fires only when a keystroke will actually be sent. The app
   wires it to hide the panel (guarded on `isVisible`, so a popover-initiated paste
   with a hidden panel does not re-run the hide bookkeeping).
4. Then target activation, the 60 ms focus settle, and the keystroke.

The app-side tail in `AppDelegate.paste` hides the panel after the result only when
it is still visible, which is now just the no-keystroke paths (`.disabled`,
`.eventCreationFailed`); a `.posted` paste was already hidden by the hook.

## The fix-13 self-write race close

Reporting the self-write to the poller only AFTER the pasteboard write left a gap: the
synchronous write happens on the main actor, but registering it with `PasteboardPoller`
requires an actor hop, and the poller's own timer loop runs concurrently on that actor.
A poll tick could wake in exactly that gap, read the live `changeCount`, find no skip
entry yet, and re-capture CopyNest's own re-placed clip as a brand-new history row (worse,
a pasted OLDER clip would then dedupe only against the current top row and reappear as a
"new" duplicate).

The fix is pre-registration, not a faster confirm:

1. `PasteCoordinator.paste` and `copyToClipboard` both call `await onBeforePasteboardWrite()`
   BEFORE `writeToPasteboard`, which the app wires to `poller.beginSelfWrite()`.
2. `PasteboardPoller` tracks `selfWritesInFlight` as a counter, not a `Bool`: the poll loop's
   very first check after waking is `if selfWritesInFlight > 0 { continue }`, before it even
   reads `changeCount`, so it cannot tick into the window at all. A counter (rather than a
   flag) means two interleaved pastes cannot have the first `endSelfWrite` reopen the window
   the second is still inside.
3. After the synchronous write (unchanged: `changeCount` is still taken in the same
   synchronous stretch, no `await` in between), `await onPasteboardWrite(count)` runs, wired to
   `poller.endSelfWrite(count)`: it records `count` in `skipChangeCounts` (so the tick this
   write eventually produces is recognized and skipped, exactly as before) and decrements
   `selfWritesInFlight`, floored at zero so a bare call with no matching `beginSelfWrite`
   stays valid.
4. There is no `await` or `throw` between begin and end besides the end call itself, so the
   counter cannot leak into a permanently-blocked state.

Cost: capture is deferred by at most the duration of one paste write. A real user copy that
lands after the write still ticks normally, because it bumps `changeCount` past the registered
value once the window closes. Two alternatives were considered and rejected: registering
`changeCount + 1` before the write (assumes the write is exactly one increment and no other
writer interleaves) and stamping a CopyNest-specific pasteboard type as a self-write signal
(adds a nonstandard type visible to every other app, when the existing poller seam already
reaches the right place). See [[fix-13-capture-single-read-toctou]] D5 for the full rationale.

## Security invariants

| Invariant | Where held |
|-----------|------------|
| A re-placed secret carries `org.nspasteboard.ConcealedType`, so other managers and our own poller skip it | `writeToPasteboard` |
| The originating app is attributed via `org.nspasteboard.source` | `writeToPasteboard` |
| The clipboard is written for every result, including `.notPermitted` (the user can always ⌘V manually) | `paste()` writes before any guard |
| `.notPermitted` never hides the panel: the Accessibility hint needs a visible panel | upfront grant guard before the hook |
| Our own write is never re-captured as a new history row, even across the actor hop between the write and the poller registration | `beginSelfWrite()` before the write, `endSelfWrite(count)` after (fix-13); the poll loop refuses to tick at all while `selfWritesInFlight > 0` |
| The paste log line is metadata only (target app + shape, never content) | `AppDelegate.paste` (feature-16) |
| Secret-shaped rows pass the Touch ID gate before any decrypt | `HistoryPanelViewModel.deliverGated`, upstream of this pipeline |

## Seams and tests

`pasteboard`, `frontmost`, `onBeforePasteboardWrite`, `onPasteboardWrite`,
`accessibilityGranted`, and `sendKeystroke` are injectable at init (defaults hit the real
system); `onBeforeKeystroke` is a settable hook, nil by default so non-app callers keep
pre-hook behavior.

| Test file | What it pins |
|-----------|--------------|
| `PasteCoordinatorTests` | marker stamping (concealed + source), plain-text mode dropping rich formats, target remembering (self/nil never clobber), the begin→write→end→hide→keystroke order (fix-13), `.notPermitted` keeping the hook uncalled with the clipboard written, `.disabled` and a nil hook leaving behavior unchanged, the poller changeCount skip |
| `PasteboardPollerTests` | the fix-13 self-write counter: no tick while a self-write is in flight, nested begin/end pairs block until all close, a bare `endSelfWrite` floors at zero without underflow, and an external copy that lands during the self-write window is not lost (it ticks once the window closes) |
| `HistoryPanelLockTests` | the upstream gate: a secret-shaped row pastes only after auth; a revealed row needs no second prompt; fail-closed on a nil/failed gate |

---
*Generated: 2026-07-05*
*Based: Sources/CopyNestCore/Security/PasteCoordinator.swift, AutoPaster.swift, AccessibilityPermission.swift, AppDelegate.paste, PasteCoordinatorTests.swift*
*Prompt: Document the paste delivery pipeline after fix-09 S2 (hide the panel before the synthesized ⌘V; grant checked upfront so .notPermitted keeps the panel open).*

*Updated: 2026-07-19*
*Based: Sources/CopyNestCore/Security/PasteCoordinator.swift, Sources/CopyNestCore/Capture/PasteboardPoller.swift, Tests/CopyNestCoreTests/{PasteCoordinatorTests,PasteboardPollerTests}.swift, docs/plan/fix-13-capture-single-read-toctou.md*
*Prompt: fix-13 D5 closed the self-write race: PasteCoordinator now calls onBeforePasteboardWrite (wired to poller.beginSelfWrite()) BEFORE the synchronous pasteboard write, not just onPasteboardWrite (poller.endSelfWrite) after it, so a poll tick can no longer land in the actor-hop gap between the write and the old after-write-only registration. Added the fix-13 section, the Begin diagram node, the onBeforePasteboardWrite seam, the PasteboardPollerTests row, and corrected the "Our own write is never re-captured" invariant to name the pre-registration mechanism.*
