# Paste delivery: clipboard write and the synthesized ⌘V
#copynest/security #arch

**Related**:

> [[design]]: architecture, security model, and the §4.5 paste flow this doc details
> [[ui-design]]: the panel surfaces (↩ / ⌥↩ / ⌘1-9 / inline button) that funnel into this path
> [[move-to-secure-arch]]: how a row becomes secret-shaped; a secured row pastes concealed through this pipeline

How a picked history row becomes the system clipboard and (optionally) a synthesized
⌘V into the app the user came from. The pipeline is `HistoryQuery.pasteRequest`
(decrypt) → `PasteCoordinator` (write + markers + targeting) → `AutoPaster` (the
keystroke). fix-09 S2 added the one ordering rule this doc exists to pin: the history
panel must be hidden BEFORE the keystroke is posted, or the paste lands in the panel
instead of the target app.

## Links
- [nspasteboard.org](http://nspasteboard.org/) (the ConcealedType / source marker conventions)

**Internal**:

- Sources/CopyNestCore/Security/PasteCoordinator.swift
- Sources/CopyNestCore/Security/AutoPaster.swift
- Sources/CopyNestCore/Security/AccessibilityPermission.swift
- Sources/CopyNestApp/AppDelegate.swift (`paste(rowID:)`, the `onBeforeKeystroke` wiring)
- Tests/CopyNestCoreTests/PasteCoordinatorTests.swift

## Key types

| Type | Role |
|------|------|
| `PasteRequest` | The decrypted payload (formats + plain text) plus the `concealed` flag and source bundle id. Built by `HistoryQuery.pasteRequest(for:)`; UI-free. |
| `PasteCoordinator` | `@MainActor`. Writes the request to the pasteboard (stamping markers), reports the self-write changeCount to the poller, remembers/restores the target app, and drives the keystroke ordering. |
| `AutoPaster` | `sendCommandV()`: checks the Accessibility grant, then posts ⌘V key-down/up via `CGEventPost` to the session HID tap. Returns `AutoPasteResult`. |
| `AccessibilityPermission` | `isGranted` (AXIsProcessTrusted) and the one-shot `prompt()`. |

## The delivery pipeline

```mermaid
flowchart TD
    Pick["User picks a row (↩ / ⌘1-9 / inline button / popover clip)"]
    Gate["HistoryPanelViewModel.deliverGated (Touch ID for secret-shaped rows)"]
    Decrypt["HistoryQuery.pasteRequest: decrypt to PasteRequest"]
    Write["writeToPasteboard: formats + ConcealedType (secrets) + org.nspasteboard.source"]
    Skip["onPasteboardWrite: poller skips our own changeCount"]
    AutoQ{"auto-paste on?"}
    GrantQ{"Accessibility granted?"}
    Hook["onBeforeKeystroke: app hides the panel (releases key focus)"]
    Activate["restoreActiveApp + 60 ms settle"]
    Key["AutoPaster.sendCommandV -> .posted"]
    Disabled[".disabled: clipboard set, user pastes manually"]
    NotPermitted[".notPermitted: panel STAYS OPEN with the Accessibility hint"]

    Pick --> Gate --> Decrypt --> Write --> Skip --> AutoQ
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

## Security invariants

| Invariant | Where held |
|-----------|------------|
| A re-placed secret carries `org.nspasteboard.ConcealedType`, so other managers and our own poller skip it | `writeToPasteboard` |
| The originating app is attributed via `org.nspasteboard.source` | `writeToPasteboard` |
| The clipboard is written for every result, including `.notPermitted` (the user can always ⌘V manually) | `paste()` writes before any guard |
| `.notPermitted` never hides the panel: the Accessibility hint needs a visible panel | upfront grant guard before the hook |
| Our own write is never re-captured as a new history row | `onPasteboardWrite` changeCount skip, before the keystroke |
| The paste log line is metadata only (target app + shape, never content) | `AppDelegate.paste` (feature-16) |
| Secret-shaped rows pass the Touch ID gate before any decrypt | `HistoryPanelViewModel.deliverGated`, upstream of this pipeline |

## Seams and tests

`pasteboard`, `frontmost`, `onPasteboardWrite`, `accessibilityGranted`, and
`sendKeystroke` are injectable at init (defaults hit the real system); `onBeforeKeystroke`
is a settable hook, nil by default so non-app callers keep pre-hook behavior.

| Test file | What it pins |
|-----------|--------------|
| `PasteCoordinatorTests` | marker stamping (concealed + source), plain-text mode dropping rich formats, target remembering (self/nil never clobber), the write→hide→keystroke order, `.notPermitted` keeping the hook uncalled with the clipboard written, `.disabled` and a nil hook leaving behavior unchanged, the poller changeCount skip |
| `HistoryPanelLockTests` | the upstream gate: a secret-shaped row pastes only after auth; a revealed row needs no second prompt; fail-closed on a nil/failed gate |

---
*Generated: 2026-07-05*
*Based: Sources/CopyNestCore/Security/PasteCoordinator.swift, AutoPaster.swift, AccessibilityPermission.swift, AppDelegate.paste, PasteCoordinatorTests.swift*
*Prompt: Document the paste delivery pipeline after fix-09 S2 (hide the panel before the synthesized ⌘V; grant checked upfront so .notPermitted keeps the panel open).*
