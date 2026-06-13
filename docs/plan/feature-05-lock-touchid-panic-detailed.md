# Feature 05 · Lock, Touch ID & panic: detailed implementation plan

**Track:** Feature  **Order:** 12  **Status:** Done* (2026-06-13; user live pass pending)  **Depends on:** feature-03 (`SearchIndex.wipe()` wired in `lockNow`), ui-05 (`detail`/`peekedID` wipe note), fix-03 (injected clock + scheduler seams), feature-02 (the KeyboardShortcuts pattern), feature-04 (the AppDelegate Sendable cleanup parked for this plan)
**Companion to:** `docs/plan/feature-05-lock-touchid-panic.md` (scope + done-criteria)

This is the implementation-ready plan against HEAD (55f9f9f). It names the exact files,
the auth seam, the locked-panel state machine, the one sanctioned mask-bypass read, the
panic sequence, the idle auto-lock, and the full wipe list. One sentence frames the
design: **a new `AuthGating` seam (LAContext, `deviceOwnerAuthentication`) gates three
things, opening the panel, revealing a masked row, and pasting a credential, while
"locked" becomes a real state that implies every in-memory plaintext holder has been
wiped.** Mask-before-decrypt stays the law everywhere; the reveal is the single, loudly
labelled exception, and it runs only after the gate says yes.

## Overview

What exists at HEAD:

- `AppDelegate.lockNow()` hides the panel and wipes the search index
  (`AppDelegate.swift:402-408`). Its own comment names this plan: gate the rebuild
  behind auth, wipe the VM's `detail`/`peekedID`, force re-auth on open.
- Three settings flags exist and are bound to live Security-tab controls, but nothing
  reads them: `requireTouchIDOnOpen` (default false), `requireTouchIDForCredentials`
  (default true), `idleLockSeconds` (default 300, picker offers 60/300/900/0=Never).
  There is no panic-binding field; the hotkey lives in KeyboardShortcuts storage, so
  **no new `AppSettings` field is needed anywhere in this plan.**
- `import LocalAuthentication` appears nowhere. The Keyboard tab advertises
  "Lock now (panic) ⌃⌥⌘L" and "⌘R Reveal credential" as static text.
- The retained VM holds plaintext across panel hides: `detail`, `peekedID`,
  `allRows`/`rows`/`searchMatchedRows` previews (ui-05's accepted residual, with the
  explicit note that feature-05's wipe list must cover it).
- PROGRESS parks two more items here: Touch-ID-gated credential paste (infra-02,
  twice) and the `token` Sendable warnings in
  `restoreAccessoryPolicyWhenSettingsCloses` (feature-04: "clean up when feature-05
  next touches AppDelegate").

The binding rules this plan inherits:

- **feature-01/ui-05:** mask-before-decrypt; the predicate family
  (`shouldMaskPreview` in Core, `maskedDisplay`/`detailDisplay` in UI) must not fork.
  New surfaces render through the family, never a local `if`.
- **fix-02:** `notExpiredCondition` is the one expiry predicate; any content-returning
  read binds `now`. This plan adds the sixth carrier.
- **fix-03:** determinism via injected `now`/`scheduleReload` and awaitable internal
  task handles; zero sleeps in tests. Every async flow added here follows it.
- **feature-03:** `lockNow` already wipes the index; the panel-open rebuild was left
  as "the seam feature-05 will gate".

### The ten decisions, locked

1. **The auth seam: `AuthGating` in `CopyNestCore/Security`** (next to
   `AccessibilityPermission` and `ScreenCapturePolicy`, the existing permission/policy
   helpers; Core stays UI-free and LocalAuthentication is not UI). One method:
   `authenticate(reason:) async -> Bool`. The concrete `SystemAuthGate` evaluates
   **`.deviceOwnerAuthentication`**, not `.deviceOwnerAuthenticationWithBiometrics`:
   the ux #9 mockup and `ui-design.md` §9 both show "or type your Mac password", the
   ux build note says "Touch ID with a password fallback", and biometrics-only would
   brick the flow on Macs without Touch ID or with the lid closed. A **fresh
   `LAContext` per call**: LAContext caches successful evaluations
   (`touchIDAuthenticationAllowableReuseDuration`), and a reused grant would let a
   reveal piggyback on a minutes-old unlock. Cancel, failure, and unavailability all
   return false; every caller fails closed. No entitlement and no Info.plist usage
   string on macOS. `SystemAuthGate` is never invoked under `swift test`; tests
   inject `FakeAuthGate`.
2. **Lock state home: the VM publishes `isLocked`; the app keeps one bool.**
   `HistoryPanelViewModel.isLocked` (`@Published private(set)`) drives rendering and
   gates every VM action. `AppDelegate.mustAuthenticateOnOpen` covers the
   VM-not-built-yet case (panic before the first panel open) and the "panic forces
   re-auth regardless of `requireTouchIDOnOpen`" rule. `openPanel()` computes
   `opensLocked = settings.requireTouchIDOnOpen || mustAuthenticateOnOpen` on EVERY
   open (both branches) and calls `vm.setLocked(opensLocked)`. **`setLocked(true)`
   always runs the full VM plaintext wipe**, so "locked implies no plaintext in the
   VM" is a single testable invariant; a Touch-ID-on-open panel cannot sit on last
   session's decrypted rows behind its lock screen.
3. **The locked panel renders ONLY a lock screen, always in full mode.** A new
   `LockView` (ux #9: lock glyph, "CopyNest is locked", an Unlock button) replaces
   the entire panel body while `isLocked`; the strip never renders locked cells
   (`requestOpen()` forces `.full` while locked; unlock restores
   `openModeForCurrentSettings()`, so a quick-strip user lands in the strip after
   auth, resized by the existing `$displayMode` sink). The password fallback is the
   SYSTEM auth sheet's own field; `LockView` never collects credentials. The app
   auto-prompts once per locked open (`requestUnlock()` after `show()`, app-driven,
   not SwiftUI `onAppear`, which does not re-fire across `orderOut`/re-show, see the
   fix-03 findings); cancel or failure keeps the lock screen up, the Unlock button
   retries, ⎋ and click-away still close. While locked, `onAppear` does NOT reload
   and the index does NOT rebuild: nothing decrypts until auth (ux #9's stated
   purpose), which also moves the launch-time index build behind the gate when
   `requireTouchIDOnOpen` is on.
4. **The reveal read: `HistoryQuery.revealContentBypassingMask(for:now:)`, the ONE
   sanctioned mask bypass.** `fullPreview` refuses masked rows by design, so the
   reveal needs its own read: an `items` existence check carrying
   `notExpiredCondition` (the **sixth** carrier; reveal must not resurrect an expired
   secret) followed by `decryptPreviewText`, with NO `shouldMaskPreview` call, named
   so nobody mistakes it for a normal read. Honestly stated: nothing
   compiler-enforces that auth ran first; any Core API is callable by future code.
   The protections are the scary name, the contract doc comment (caller must have
   passed `AuthGating` on this invocation path; result is memory-only, render-only
   through the shims' reveal slot, never logged/indexed/persisted), the single call
   site (`toggleReveal`, after the gate), and the tests that lock the ordering.
5. **Reveal UI and state: an eye in the inline cluster + ⌘R, plaintext in one VM
   dict.** Secret-shaped rows (decided by `maskedDisplay(for:isMasked:false)`
   returning `.masked`, reusing the family, never a new predicate) grow a leading
   eye button in the ui-03 cluster; ⌘R toggles the selected row. Reveal: gate (when
   `requireTouchIDForCredentials` is on) → the bypass read → store in
   `revealedContent: [UUID: String]`. Hide (eye again) is instant and unprompted.
   The dict is THE only UI home of revealed plaintext: cleared on every panel hide
   (`panelDidHide`, "re-masks when the panel closes" per ux #8), cleared by the lock
   wipe, and pruned on every reload to ids still in `allRows` (a revealed credential
   whose TTL fires cannot leave orphaned plaintext). Display routing extends the
   existing shims with a defaulted `revealedText: String?` parameter instead of
   forking them; precedence inside the one gate: **recording mask beats reveal beats
   the credential mask**. The strip and the search index never see revealed text.
6. **Gated credential paste ships here** (closing the infra-02 deferral, parked
   twice in PROGRESS for feature-05). Reveal-gating without paste-gating is theater:
   ↩ writes the same secret to the system pasteboard with zero friction. All seven
   paste entry points (↩, ⌥↩, ⌘1-9, bare digits, inline button, strip cell,
   paste-on-select) already funnel through the VM's three `paste*` methods; they now
   route through one private `requestPaste(id:asPlainText:)` that runs the gate for
   a secret-shaped row when `requireTouchIDForCredentials` is on. A row the user
   revealed this session pastes without a second prompt (`revealedContent[id]` is
   the proof of a seconds-old grant). Non-secret rows are entirely unaffected.
7. **Panic: `.panicLock`, default ⌃⌥⌘L, registered globally** via KeyboardShortcuts
   (same pattern as `.showHistory`), so it fires with the panel closed, which is the
   point of a panic key. The menu's Lock Now and the hotkey run the same
   `lockNow(forceReauthOnNextOpen: true)`: set `mustAuthenticateOnOpen` (re-auth on
   next open REGARDLESS of `requireTouchIDOnOpen`; an explicit lock means "unlocking
   takes me"), snap-hide the panel, `setLocked(true)` (the full VM wipe), wipe the
   index. **`ocrTask` is deliberately left alone**: after `wipe()` the index actor's
   `add` no-ops (`guard let dbQueue`), so a late OCR completion cannot repopulate a
   wiped index; its `attachOCRText` lands encrypted-at-rest behind the expiry gate,
   which is desirable, not a leak; and cancelling cannot reclaim the in-flight
   Vision memory anyway. Analyzed safe, documented in Risks.
8. **Idle auto-lock ships in v1** (the `idleLockSeconds` field and its picker already
   exist; per the scoping rule, the timer comes with them). Mechanism: the VM arms
   ONE handle in `panelDidHide()` at `now() + idleLockSeconds` using the existing
   injected `scheduleReload` seam (a second `AnyCancellable`, fix-03 style, zero new
   machinery), cancelled by `onAppear` on the next open; 0 = Never arms nothing.
   Fire → `onIdleLock` callback → `lockNow(forceReauthOnNextOpen: false)`: the wipe
   always happens, but the next open demands auth only if `requireTouchIDOnOpen` is
   on (design.md §6.4: "re-opening requires Touch ID *if enabled*, or simply
   re-decrypting"). An OPEN panel never idle-locks in v1 (the user is present;
   named in Non-goals).
9. **Settings surface: read the three existing flags, add nothing.** All three
   Security-tab controls are already live-bound and merely inert; no un-disabling
   needed. The only Settings UI change: the Keyboard tab's static
   "Lock now (panic) ⌃⌥⌘L" row becomes a `KeyboardShortcuts.Recorder(for: .panicLock)`
   (rebindable, persisted by the package, matching `.showHistory`). Defaults are
   already consent-correct: `requireTouchIDOnOpen` off (no surprise auth wall),
   `requireTouchIDForCredentials` on (concealed-by-default; gating reveal AND paste
   of secrets is what the label promises).
10. **The Sendable cleanup** (`restoreAccessoryPolicyWhenSettingsCloses`): drop the
    mutable `token` local captured in the `@Sendable` handler. The observer is
    stored in an instance property and **never removed**: the Settings window is
    created once and reused (`isReleasedWhenClosed = false`), the method runs
    exactly once, and the old remove-on-first-fire shape had a real bug, after the
    first close the observer was gone, so every later Settings close left the app
    `.regular` with a lingering Dock icon. One change kills the two warnings and the
    regression.

## The wipe list, exactly

Every in-memory plaintext holder at HEAD, and what clears it:

| Holder | Layer | Contains | Wiped by |
|---|---|---|---|
| `HistoryPanelViewModel.detail` | UI | full decrypted text of one non-secret row | `setLocked(true)` wipe (panic, idle, every locked open). Plain hide still keeps it (the ui-05 decision stands; now bounded by idle lock) |
| `HistoryPanelViewModel.peekedID` | UI | row id of an open peek (metadata, cleared with its detail) | same wipe |
| `allRows` / `rows` / `searchMatchedRows` | UI | mask-gated 140-char previews of non-secret rows | same wipe. Wiping cannot break the next open: `onAppear` → `reload()` repopulates on every open |
| `searchText` | UI | the user's typed needle (can itself be sensitive, the feature-03 logging rationale) | same wipe |
| `revealedContent` (new) | UI | post-auth revealed secrets | EVERY `panelDidHide()` (ux #8 re-mask-on-close), the lock wipe, and a reload prune to surviving ids |
| `detailTask` / `searchTask` / `revealTask` / `pasteGateTask` in flight | UI | a pending decrypt/result | cancelled first in the wipe, so a late result cannot repopulate a wiped field |
| `SearchIndex` | Core | the decrypted non-secret corpus | `searchIndex.wipe()` in `lockNow` (wired by feature-03); rebuild now happens only post-auth |
| `CaptureCoordinator.ocrTask` in flight | Core | image bytes + recognized text mid-Vision | deliberately untouched; see decision 7 and Risks (no index leak possible: `add` no-ops on a wiped index) |
| System pasteboard | OS | whatever the user last copied/pasted | **out of scope**: it is shared, user-visible OS state that every app reads; CopyNest wrote it only on an explicit paste, and clearing it on panic would clobber the user's working clipboard |
| `AppDelegate` | App | nothing: `PasteRequest` is task-local inside `paste(rowID:)`, settings/keys are not clipboard content | n/a |
| `expiryReloadHandle` | UI | metadata only (a date) | cancelled on hide, as today |

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Security/AuthGate.swift` **(new)** | `AuthGating` protocol + `SystemAuthGate` (`deviceOwnerAuthentication`, fresh `LAContext` per call, fail-closed Bool) |
| `Sources/CopyNestCore/Storage/HistoryQuery.swift` | `revealContentBypassingMask(for:now:)`: the sanctioned bypass, sixth `notExpiredCondition` carrier, contract doc comment |
| `Sources/CopyNestUI/Hotkey/GlobalHotkey.swift` | `.panicLock` name (⌃⌥⌘L default) + `registerPanicLock(_:)` |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | `isLocked` + `setLocked` + `wipeInMemoryPlaintext`, `requestUnlock` + `unlockTask`, `revealedContent` + `toggleReveal` + `revealTask`, the `requestPaste` funnel + `pasteGateTask`, idle handle in `panelDidHide`, lock-aware `requestOpen`/`onAppear`, reload prune, `revealedText` params on `maskedDisplay`/`detailDisplay`, new defaulted init params (`authGate:`, `onUnlock:`, `onIdleLock:`) |
| `Sources/CopyNestUI/Panel/LockView.swift` **(new)** | the locked panel body (ux #9) |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | locked branch renders `LockView`; key monitor: locked gating + ⌘R; row wiring (`revealedText:`/`onToggleReveal:`); pane + peek `revealedText` pass-through |
| `Sources/CopyNestUI/Panel/HistoryRowView.swift` | leading eye button in the inline cluster for secret-shaped rows; `revealedText` into `maskedDisplay` |
| `Sources/CopyNestUI/Panel/DetailPaneView.swift` | `revealedText` param into `detailDisplay` |
| `Sources/CopyNestUI/Settings/SettingsView.swift` | Keyboard tab: `Recorder(for: .panicLock)` replaces the static panic row |
| `Sources/CopyNestApp/AppDelegate.swift` | `lockNow(forceReauthOnNextOpen:)`, `mustAuthenticateOnOpen`, locked `openPanel` wiring + auto-prompt, auth-gated index rebuild (bootstrap + open), panic hotkey registration, `onUnlock`/`onIdleLock` wiring, `settingsCloseObserver` Sendable cleanup |
| `Tests/CopyNestCoreTests/HistoryQueryRevealTests.swift` **(new)** | the bypass-read contract (7 cases) |
| `Tests/CopyNestUITests/HistoryPanelLockTests.swift` **(new)** | `FakeAuthGate` + the lock/reveal/paste-gate/idle/shim flows (29 cases) |

Untouched on purpose: `QuickStripView.swift` (the defaulted shim param means strip
cells keep masking; no reveal in the strip), `CaptureCoordinator.swift` (decision 7),
`PanelWindow.swift` (every hide already funnels through `onHide`).

## Implementation steps

### Step 1: `AuthGate.swift` (the new Core seam)

`Sources/CopyNestCore/Security/AuthGate.swift`, GPL header as usual.

```swift
import Foundation
#if canImport(LocalAuthentication)
import LocalAuthentication
#endif

/// User-presence gate for the locked panel, the credential reveal, and the gated
/// credential paste. One async question: is the person at the keyboard the owner?
/// Implementations must never cache an answer; every call is a fresh check.
public protocol AuthGating: Sendable {
    /// `reason` completes the system sheet's sentence ("CopyNest is trying to ...").
    /// Returns true only on a fresh successful authentication. Cancel, failure, and
    /// unavailability all return false; callers fail closed.
    func authenticate(reason: String) async -> Bool
}

#if canImport(LocalAuthentication)
/// LAContext-backed gate. Policy is deviceOwnerAuthentication: Touch ID (or Apple
/// Watch) with the user's login password as the system-provided fallback, matching
/// ux #9 / ui-design.md §9 ("or type your Mac password"). The biometrics-only
/// policy would dead-end Macs without Touch ID and closed-lid MacBooks.
/// A FRESH context per call: LAContext caches successful grants
/// (touchIDAuthenticationAllowableReuseDuration), and a reused context would let a
/// reveal ride a minutes-old unlock. No entitlement on macOS; no usage string
/// (NSFaceIDUsageDescription is iOS-only).
public struct SystemAuthGate: AuthGating {
    public init() {}

    public func authenticate(reason: String) async -> Bool {
        let context = LAContext()
        do {
            return try await context.evaluatePolicy(.deviceOwnerAuthentication,
                                                    localizedReason: reason)
        } catch {
            return false // LAError (userCancel, no password set, ...) = not authenticated
        }
    }
}
#endif
```

The three reason strings used in this plan (static, content-free, never interpolated):
"unlock your clipboard history", "reveal a stored credential",
"paste a stored credential".

### Step 2: the reveal read in `HistoryQuery`

`Sources/CopyNestCore/Storage/HistoryQuery.swift`, after `fullPreview`:

```swift
/// THE ONE SANCTIONED MASK BYPASS (feature-05 inline reveal). Decrypts a row's
/// plain-text payload WITHOUT running shouldMaskPreview, so it can return a
/// credential's content. The compiler cannot enforce the call rules (any Core API
/// is callable by future code); this contract, the single call site, and the
/// feature-05 tests are the protection:
///   1. The caller MUST have passed the AuthGating gate on this same invocation
///      path. The only sanctioned caller is HistoryPanelViewModel.toggleReveal,
///      after authenticate() returned true.
///   2. The result is in-memory only, renders only through the display shims'
///      revealedText slot, is never logged, never indexed, never persisted, and
///      is cleared on panel hide and lock.
///   3. The expiry gate still applies (sixth notExpiredCondition carrier): an
///      expired unpinned secret stays unrevealable; reveal must not resurrect it.
/// Returns nil for a missing/expired row or one with no decryptable plain text.
public func revealContentBypassingMask(for id: UUID, now: Date = Date()) async throws -> String? {
    try await dbQueue.read { db in
        guard try Row.fetchOne(
            db,
            sql: "SELECT 1 FROM items WHERE id = ? AND \(Self.notExpiredCondition)",
            arguments: [id.uuidString, now.timeIntervalSince1970]
        ) != nil else { return nil }
        return Self.decryptPreviewText(db: db, itemID: id, crypto: crypto)
    }
}
```

Notes the implementer should not re-litigate: the read is deliberately unconditional
about row shape (it returns text for a non-secret row too; the VM only calls it for
masked-shape rows, and gating shape here would mean a second predicate to drift).
Verbatim text, no collapse, no cap: the row renders it through `Text` with the
density's `lineLimit`, the detail pane scrolls it. v1 reveals the plain-text payload
only; an image-only credential row reveals nothing (nil, no error UI).

### Step 3: the VM lock state machine

`Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`. New state, following the
established patterns exactly:

```swift
@Published public private(set) var isLocked: Bool = false
/// Post-auth revealed plaintext, keyed by row id: THE only UI-layer home of a
/// masked row's content. Populated exclusively by toggleReveal after the auth
/// gate passes; cleared on every panel hide and lock; pruned on reload.
@Published public private(set) var revealedContent: [UUID: String] = [:]

private let authGate: AuthGating?
/// App hook on a successful unlock: clear the re-auth flag, rebuild the index.
private let onUnlock: () -> Void
/// App hook when the idle timer fires against a hidden panel: lockNow(false).
private let onIdleLock: () -> Void
/// Awaitable handles, internal for tests (the fix-03 rule: no sleeps).
var unlockTask: Task<Void, Never>?
var revealTask: Task<Void, Never>?
var pasteGateTask: Task<Void, Never>?
/// The pending idle auto-lock, armed on hide, cancelled on open. Same
/// release-cancels mechanism as expiryReloadHandle, same injected scheduler.
private var idleLockHandle: AnyCancellable?
```

Init grows three defaulted params (after `searchIndex:` / after `onDelete:`, the
established non-breaking pattern): `authGate: AuthGating? = nil`,
`onUnlock: @escaping () -> Void = {}`, `onIdleLock: @escaping () -> Void = {}`.

The state transitions:

```swift
/// The app sets the lock state on EVERY open and on lockNow. Locking wipes:
/// "locked implies no plaintext in the VM" is the invariant the tests assert, so
/// a panel that opens locked cannot hold last session's rows behind the lock
/// screen. Unlocking only clears the flag; requestUnlock owns the reload.
public func setLocked(_ locked: Bool) {
    isLocked = locked
    guard locked else { return }
    idleLockHandle = nil          // already locked; nothing left for the timer to wipe
    wipeInMemoryPlaintext()
}

/// Every in-memory plaintext holder the VM owns, dropped in one place (the
/// feature-05 wipe list). In-flight tasks are cancelled FIRST so a late result
/// cannot repopulate a wiped field.
private func wipeInMemoryPlaintext() {
    detailTask?.cancel()
    searchTask?.cancel()
    revealTask?.cancel()
    pasteGateTask?.cancel()
    detail = nil
    peekedID = nil
    revealedContent = [:]
    allRows = []
    rows = []
    searchMatchedRows = []
    selectedID = nil
    searchText = ""               // a typed needle can itself be sensitive (feature-03 rule)
}

/// Open-from-closed: a locked panel always presents the lock screen in the full
/// layout; the strip never renders locked cells. Unlock restores the settings mode.
public func requestOpen() {
    displayMode = isLocked ? .full : openModeForCurrentSettings()
}

public func onAppear() {
    idleLockHandle = nil          // the panel is in use; idle starts at the next hide
    guard !isLocked else { return }   // nothing decrypts until auth (ux #9)
    Task { await reload() }
}

/// Run the auth gate and unlock on success. One attempt in flight at a time (a
/// second ⌥⌘V while the system sheet is up must not stack prompts). Failure or
/// cancel keeps the lock screen; the Unlock button retries; nil gate fails closed.
public func requestUnlock() {
    guard isLocked, unlockTask == nil else { return }
    unlockTask = Task { [weak self] in
        defer { self?.unlockTask = nil }
        guard let self, let gate = self.authGate else { return }
        guard await gate.authenticate(reason: "unlock your clipboard history"),
              !Task.isCancelled
        else { return }
        self.isLocked = false
        self.displayMode = self.openModeForCurrentSettings()
        self.onUnlock()           // app: clear mustAuthenticateOnOpen, rebuild the index
        await self.reload()
    }
}
```

`panelDidHide()` gains the reveal clear and the idle arm (the expiry cancel is
unchanged):

```swift
public func panelDidHide() {
    expiryReloadHandle = nil
    revealedContent = [:]         // revealed plaintext re-masks on close (ux #8)
    revealTask?.cancel()
    pasteGateTask?.cancel()
    unlockTask?.cancel()          // ⎋ during the auth sheet: drop the pending unlock
    let idle = TimeInterval(settings.idleLockSeconds)
    idleLockHandle = (idle > 0 && !isLocked)
        ? scheduleReload(now().addingTimeInterval(idle)) { [weak self] in self?.onIdleLock() }
        : nil
}
```

And `reload()` gains one prune line after `allRows` is fetched, before `refilter()`:

```swift
revealedContent = revealedContent.filter { entry in
    allRows.contains { $0.id == entry.key }   // a departed (expired/deleted) row leaves no orphaned plaintext
}
```

`requestUnlock` adds a `!Task.isCancelled` guard after the await so a hide during
the sheet cannot unlock a hidden panel.

### Step 4: reveal + the gated paste funnel (VM)

Reveal:

```swift
/// The eye / ⌘R. Hide is instant and unprompted (re-concealing needs no proof).
/// Reveal: only for a masked-shape row, gated by requireTouchIDForCredentials
/// (default on; off means the explicit eye click is the consent), then the ONE
/// sanctioned bypass read. Auth strictly precedes the decrypt: on a failed or
/// cancelled gate the query is never reached.
public func toggleReveal(rowID: UUID?) {
    guard !isLocked, let id = rowID else { return }
    if revealedContent[id] != nil {
        revealedContent[id] = nil
        return
    }
    guard let row = allRows.first(where: { $0.id == id }),
          case .masked = maskedDisplay(for: row, isMasked: false)
    else { return }               // non-secret rows have nothing to reveal
    revealTask?.cancel()
    revealTask = Task { [weak self] in
        guard let self else { return }
        if self.settings.requireTouchIDForCredentials {
            guard let gate = self.authGate,
                  await gate.authenticate(reason: "reveal a stored credential")
            else { return }       // fail closed; revealedContent stays empty
        }
        guard !Task.isCancelled, !self.isLocked,
              let text = try? await self.query.revealContentBypassingMask(for: id, now: self.now()),
              !text.isEmpty
        else { return }
        self.revealedContent[id] = text
    }
}
```

The paste funnel. The three public paste methods keep their signatures and bodies
minus the `onPaste` call, which moves into:

```swift
/// THE paste chokepoint: ↩, ⌥↩, ⌘1-9, bare digits, the inline button, the strip
/// cell, and paste-on-select all funnel here (they already converge on the three
/// paste* methods; those now call this). A secret-shaped row with the credential
/// gate on must pass auth before onPaste fires; a row revealed this session is
/// pre-authed (revealedContent[id] is the proof of a seconds-old grant). Closes
/// the infra-02 deferral of Touch-ID-gated credential paste.
private func requestPaste(id: UUID, asPlainText: Bool) {
    guard !isLocked else { return }
    let secretShaped: Bool = allRows.first(where: { $0.id == id }).map { row in
        if case .masked = maskedDisplay(for: row, isMasked: false) { return true }
        return false
    } ?? false
    guard settings.requireTouchIDForCredentials, secretShaped, revealedContent[id] == nil else {
        onPaste(id, asPlainText)  // non-secret, gate off, or already revealed: as today
        return
    }
    pasteGateTask?.cancel()
    pasteGateTask = Task { [weak self] in
        guard let self, let gate = self.authGate else { return }  // fail closed for secrets
        guard await gate.authenticate(reason: "paste a stored credential"),
              !Task.isCancelled, !self.isLocked
        else { return }
        self.onPaste(id, asPlainText)
    }
}
```

`pasteSelected(asPlainText:)`, `pasteRow(at:asPlainText:)`, and
`pasteRow(id:asPlainText:)` each become a one-line resolve-then-`requestPaste`.

The display shims grow the reveal slot (defaulted, so every existing call site,
including the strip cell, compiles unchanged and keeps masking):

```swift
/// ... existing doc comment, plus: `revealedText` is the ONE sanctioned mask
/// bypass (feature-05). Callers pass it only from
/// HistoryPanelViewModel.revealedContent, which is populated exclusively after
/// the auth gate; the shim itself never decrypts. Precedence: the recording mask
/// beats the reveal beats the credential mask, so a revealed secret still hides
/// from a live recording.
public func maskedDisplay(for row: HistoryRow, isMasked: Bool, revealedText: String? = nil) -> RowDisplayText {
    if isMasked {
        return .masked(count: min(28, max(8, row.preview.count)))
    }
    if let revealedText {
        return .text(revealedText)
    }
    if row.redacted || row.primaryType == .credential {
        return .masked(count: min(28, max(8, row.preview.count)))
    }
    return .text(row.preview.isEmpty ? "(empty)" : row.preview)
}

public func detailDisplay(for detail: ItemDetail, isMasked: Bool, revealedText: String? = nil) -> RowDisplayText {
    if isMasked { return .masked(count: 12) }
    if let revealedText { return .text(revealedText) }
    switch detail.body {
    case .masked: return .masked(count: 12)
    case .text(let text): return .text(text.isEmpty ? "(empty)" : text)
    }
}
```

(The current first line of `maskedDisplay` is the combined
`isMasked || redacted || credential` test; splitting it is behavior-identical when
`revealedText` is nil, which the existing suite proves for free.)

### Step 5: the views

**`LockView.swift` (new, `Sources/CopyNestUI/Panel/`):**

```swift
/// The locked panel body (ux #9 / ui-design.md §9): lock glyph, the product line,
/// one Unlock button that re-runs the gate. The password fallback is the SYSTEM
/// auth sheet's own field (deviceOwnerAuthentication provides it); this view never
/// collects credentials and renders no history content.
struct LockView: View {
    @ObservedObject var viewModel: HistoryPanelViewModel

    var body: some View {
        VStack(spacing: 14) {
            Spacer()
            Image(systemName: "lock.fill")
                .font(.system(size: 30))
                .foregroundStyle(.secondary)
            Text("CopyNest is locked")
                .font(.system(size: 17, weight: .semibold))
            Text("Touch ID or your password to view your history")
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
            Button("Unlock") { viewModel.requestUnlock() }
                .keyboardShortcut(.defaultAction)
            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
```

**`HistoryPanelView.body`** gains the locked branch around the existing mode switch
(the key monitor and onAppear stay on the outer `Group`, installed once):

```swift
Group {
    if viewModel.isLocked {
        LockView(viewModel: viewModel)
            .frame(width: paneOn ? QuickStripView.fullWithPaneSize.width
                                 : QuickStripView.fullSize.width,
                   height: QuickStripView.fullSize.height)
            .background(.regularMaterial)
    } else {
        switch viewModel.displayMode {
        case .strip: QuickStripView(viewModel: viewModel)
        case .full:  fullBody
        }
    }
}
```

(The lock screen fills whatever full-mode size the window already has; no new sizing
seam. It lives in the same capture-protected `PanelWindow`.)

**Key monitor**, immediately after the `guard event.window is PanelWindow` line:
while locked, ⎋ closes, ↩ retries the unlock, and every other panel key is inert
(no digit-paste, no arrows, no Space; there is no text field behind the lock screen,
but the monitor must not reach the paste handlers):

```swift
let locked = MainActor.assumeIsolated { viewModel.isLocked }
if locked {
    if event.keyCode == 53 { MainActor.assumeIsolated { viewModel.close() }; return nil }
    if event.keyCode == 36 { MainActor.assumeIsolated { viewModel.requestUnlock() }; return nil }
    return event
}
```

Plus ⌘R in the unlocked section (before the digit handling):

```swift
if flags.contains(.command), event.charactersIgnoringModifiers == "r" {
    MainActor.assumeIsolated { viewModel.toggleReveal(rowID: viewModel.selectedID) }
    return nil
}
```

**`HistoryRowView`**: two new defaulted params, `revealedText: String? = nil` and
`onToggleReveal: () -> Void = {}`. `content`'s switch calls
`maskedDisplay(for: row, isMasked: isMasked, revealedText: revealedText)`. The
cluster gains a leading eye for secret-shaped rows (shape decided by the family,
never a new predicate):

```swift
private var isSecretShaped: Bool {
    if case .masked = maskedDisplay(for: row, isMasked: false) { return true }
    return false
}
// First in inlineActionCluster, before Paste:
if isSecretShaped {
    inlineActionButton(
        systemName: revealedText == nil ? "eye" : "eye.slash",
        help: revealedText == nil ? "Reveal (Touch ID)" : "Hide",
        action: onToggleReveal
    )
}
```

The eye rides the ui-03 cluster visibility (selected or hovered, `inlineActions` on),
per the ux #8 decision ("the same .row-actions slot"); ⌘R works regardless.

**`HistoryPanelView.rowList`** passes
`revealedText: viewModel.revealedContent[row.id]` and
`onToggleReveal: { viewModel.toggleReveal(rowID: row.id) }` into the row, and
`revealedText: viewModel.detail.flatMap { viewModel.revealedContent[$0.id] }` into
both `DetailPaneView` call sites (pane and peek). **`DetailPaneView`** gains
`var revealedText: String? = nil` and feeds it to `detailDisplay`.

### Step 6: panic hotkey + AppDelegate

**`GlobalHotkey.swift`:**

```swift
public extension KeyboardShortcuts.Name {
    /// ⌃⌥⌘L, user-rebindable in Settings. System-wide: panic must work while the
    /// panel is closed and CopyNest is not frontmost.
    static let panicLock = Self("panicLock", default: .init(.l, modifiers: [.control, .option, .command]))
}

public static func registerPanicLock(_ handler: @escaping @MainActor () -> Void) {
    KeyboardShortcuts.onKeyDown(for: .panicLock) {
        MainActor.assumeIsolated { handler() }
    }
}
```

**`AppDelegate`:**

```swift
/// True after a panic / Lock Now until the next successful unlock: the next panel
/// open must authenticate even when requireTouchIDOnOpen is off ("I locked it;
/// unlocking takes me"). Also covers a panic fired before the VM ever existed.
private var mustAuthenticateOnOpen = false

/// Panic (⌃⌥⌘L), the menu's Lock Now (both forceReauthOnNextOpen: true), and the
/// idle timer (false: wipe always, re-auth only if requireTouchIDOnOpen). Order:
/// flag, snap-hide (onHide clears revealed + schedules), VM wipe, index wipe.
/// ocrTask is deliberately not cancelled: a late index add no-ops against the
/// wiped index, and the encrypted attach is wanted (see the plan's decision 7).
private func lockNow(forceReauthOnNextOpen: Bool = true) {
    if forceReauthOnNextOpen { mustAuthenticateOnOpen = true }
    panel?.hide()
    panelVM?.setLocked(true)
    Task { await searchIndex?.wipe() }
}
```

`configureMenuBar()` registers the second hotkey next to the first:

```swift
GlobalHotkey.registerPanicLock { [weak self] in self?.lockNow() }
```

(`case .lockNow: self.lockNow()` in the menu switch keeps compiling; the defaulted
param gives it panic semantics.)

`openPanel()` reworked head and both branches:

```swift
private func openPanel() {
    purgeExpiredClips()                       // metadata-only deletion; safe while locked
    let opensLocked = settings.requireTouchIDOnOpen || mustAuthenticateOnOpen
    // The post-lock rebuild moves behind the gate (the feature-03 hand-off):
    // building the index decrypts every non-secret row, which must not happen
    // before the user authenticates.
    if !opensLocked { rebuildSearchIndexIfNeeded() }
    if let panel {
        panelVM?.showsAccessibilityHint = !AccessibilityPermission.isGranted
        panelVM?.setLocked(opensLocked)
        panelVM?.requestOpen()
        sizeWindowToMode()
        panel.show()
        panelVM?.onAppear()
        if opensLocked { panelVM?.requestUnlock() }   // auto-prompt; Unlock button = retry
        return
    }
    guard let query = historyQuery else { return }
    let vm = HistoryPanelViewModel(
        query: query,
        settings: settings,
        searchIndex: searchIndex,
        authGate: SystemAuthGate(),
        onClose: { [weak self] in self?.panel?.hide() },
        onSettingsChange: { [weak self] in self?.update(settings: $0) },
        onPaste: { [weak self] id, asPlainText in self?.paste(rowID: id, asPlainText: asPlainText) },
        onPin: { [weak self] id in self?.pin(rowID: id) },
        onDelete: { [weak self] id in self?.delete(rowID: id) },
        onUnlock: { [weak self] in
            self?.mustAuthenticateOnOpen = false
            self?.rebuildSearchIndexIfNeeded()
        },
        onIdleLock: { [weak self] in self?.lockNow(forceReauthOnNextOpen: false) }
    )
    vm.showsAccessibilityHint = !AccessibilityPermission.isGranted
    vm.setLocked(opensLocked)
    vm.requestOpen()
    // ... existing window/observer construction unchanged ...
    sizeWindowToMode()
    window.show()
    if opensLocked { vm.requestUnlock() }
}
```

`bootstrap()`'s tail call becomes conditional:

```swift
// Build the index at launch only when the panel itself is ungated; with
// Touch-ID-on-open set, the first build waits for the first successful unlock
// (nothing decrypts before auth, ux #9).
if !settings.requireTouchIDOnOpen { rebuildSearchIndexIfNeeded() }
```

The Sendable cleanup (decision 10):

```swift
/// The willClose observer for the (reused) Settings window. Registered once when
/// the window is first created and intentionally never removed: the window lives
/// for the app's lifetime (isReleasedWhenClosed = false). The previous shape
/// removed it inside the handler via a mutable `token` local, which was both the
/// Swift 6 Sendable warning and a bug: after the first close the observer was
/// gone, so later Settings closes left the .regular policy (lingering Dock icon).
private var settingsCloseObserver: NSObjectProtocol?

private func restoreAccessoryPolicyWhenSettingsCloses(_ window: NSWindow) {
    settingsCloseObserver = NotificationCenter.default.addObserver(
        forName: NSWindow.willCloseNotification, object: window, queue: .main
    ) { _ in
        MainActor.assumeIsolated { NSApp.setActivationPolicy(.accessory) }
    }
}
```

### Step 7: the Settings keyboard row

`SettingsView.swift`, `KeyboardTab`: replace
`LabeledRow("Lock now (panic)", value: "⌃⌥⌘L")` with

```swift
HStack {
    Text("Lock now (panic)").frame(width: 200, alignment: .leading)
    KeyboardShortcuts.Recorder(for: .panicLock)
}
```

No Security-tab change: all three flags' controls are already live-bound; this plan
makes them mean something. (The in-panel "⌘R Reveal credential" row is already
listed and becomes true.)

## Security invariants

- **Auth-before-decrypt, everywhere.** The locked VM never calls
  `recent`/`fullPreview` (`onAppear` guards; `setLocked` wiped what existed); the
  index rebuild runs only on an ungated open, an ungated launch, or `onUnlock`;
  `toggleReveal` and `requestPaste` await the gate BEFORE any query, so a failed or
  cancelled prompt never reaches a decrypt.
- **The reveal is the ONE sanctioned mask bypass.** `revealContentBypassingMask` is
  the only read in the codebase that skips `shouldMaskPreview`, it is named to be
  un-mistakable, it still carries `notExpiredCondition` (sixth carrier: reveal
  cannot resurrect an expired secret), and its only sanctioned caller is
  `toggleReveal` post-gate. Honestly: nothing compiler-enforces rule 1; review and
  the tests are the protection, stated in the contract comment.
- **Locked implies wiped.** `setLocked(true)` always runs the full wipe (the table
  above); the tests assert every holder empty and every in-flight task cancelled.
  No plaintext survives a lock, a panic, or an idle fire.
- **Revealed plaintext is bounded.** One dict, populated only post-auth, cleared on
  EVERY hide (ux #8 re-mask-on-close), cleared by the lock wipe, pruned on reload
  to surviving rows. It renders only through the shims' `revealedText` slot; the
  recording mask beats it (a revealed secret still hides from a live recording);
  the strip and the search index never see it; it is never logged.
- **Panic forces re-auth regardless of settings**; idle lock wipes always and
  re-auths only when `requireTouchIDOnOpen` is on (design.md §6.4). The panic
  hotkey is system-wide and works with the panel closed.
- **Fail closed.** A nil gate, an LAError, a cancelled sheet, or a Mac with no
  password all leave the panel locked / the secret masked / the paste unfired. The
  Settings window stays ungated as the escape hatch for the toggle itself.
- **No content in logs.** No new log lines carry content; the auth reason strings
  are static; failure paths are silent (the staying-locked screen is the feedback).
- **The pasteboard is out of scope** (system-owned, user-visible, shared state;
  CopyNest wrote it only on an explicit paste; clearing on panic would clobber the
  user's working clipboard). Stated in the wipe table.
- **No new entitlements; nothing leaves the device.** LocalAuthentication needs no
  entitlement or usage string on macOS. The lock screen lives in the same
  capture-protected `PanelWindow` (`sharingType` untouched).
- **Untouched and verified by the suite:** the predicate family does not fork (the
  shims gain a slot, not a sibling), purge cadences, pinned-survive-TTL, the
  ConcealedType re-place marker on paste, screen-capture protection.

## Non-goals

- **Touch ID re-reveal of single items DURING the recording mask** (ux #7's "Touch
  ID to reveal an item" banner hint): in v1 the recording mask beats the reveal,
  full stop. A per-item recording-mask override is its own UX decision later.
- **Drag-out Touch ID guard** (design.md §6.5 item 4): no drag-out exists yet.
- **The menu-bar "Locked" icon state** (ux #1): ui-08 owns the icon-state rework;
  noted there.
- **Idle auto-lock of an OPEN panel**: v1 arms the timer at hide. A user staring at
  the open panel is present; the recording mask and capture protection cover the
  over-the-shoulder cases. Revisit with live feedback.
- **Locking the store or the key**: this is a UI/memory lock. The master key stays
  loaded (whole-DB encryption is feature-10, Secure Enclave wrap is feature-11);
  "locked" means no plaintext in memory and no read path until auth.
- **A custom password field in `LockView`**: the system sheet owns the fallback
  (the ui-design §9 mockup's field is illustrative of that sheet).
- **Byte-level zeroization of freed memory**: same accepted residual as ui-05 and
  feature-03; "wiped" means unreferenced and unqueryable, not scrubbed pages.
- **⌥⌘T plain-text-mode toggle** (also a static Keyboard-tab row): unrelated scope.
- **Re-key / rotate encryption key** (design.md §6.4): separate plan; the Security
  tab button stays a stub.

## Test plan

XCTest, zero sleeps, all async via awaitable task handles and the injected
clock/scheduler pair (fix-03 style). The fake gate mirrors `FakeSearchIndex`:

```swift
final class FakeAuthGate: AuthGating, @unchecked Sendable {
    var result: Bool
    private(set) var reasons: [String] = []
    init(result: Bool) { self.result = result }
    func authenticate(reason: String) async -> Bool {
        reasons.append(reason)
        return result
    }
}
```

`HistoryPanelLockTests` builds its harness from the existing patterns: the
store-backed `makeViewModelWithStore` shape from `HistoryPanelViewModelTests`
(extended with `authGate:`/`onUnlock:`/`onIdleLock:`/`now:`/`scheduleReload:`), the
clock + scheduler spy from `HistoryPanelExpiryReloadTests`, plus an
`insertCredentialItem` helper (a text payload on a `.credential`-typed item, the
`HistoryQueryFullPreviewTests` shape). `SystemAuthGate` itself is never invoked
under `swift test` (it would block on a real auth sheet); it is review + live-pass
verified.

### `HistoryQueryRevealTests.swift` (new, Core, on `ClipStoreTestCase`, 7 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testRevealReturnsCredentialPlaintext` | the bypass works: a `.credential` row's exact stored text comes back (the same row `fullPreview` answers with `.masked`) |
| 2 | `testRevealReturnsRedactedRowText` | the `redacted` flag does not block the sanctioned bypass (any masked-shape row is revealable) |
| 3 | `testRevealExpiredUnpinnedReturnsNil` | the sixth `notExpiredCondition` carrier: an expired secret stays unrevealable, no decrypt (fixed `now` injected) |
| 4 | `testRevealExpiredPinnedReturnsText` | pin is the explicit keep, everywhere (the fix-02 rule) |
| 5 | `testRevealMissingRowReturnsNil` | a deleted id answers nil, no throw |
| 6 | `testRevealImageOnlyRowReturnsNil` | no plain-text payload → nil (v1 reveals text only) |
| 7 | `testRevealPlainRowReturnsText` | the read is deliberately shape-unconditional (documented); a non-secret row returns the same text `fullPreview` gives |

### `HistoryPanelLockTests.swift` (new, UI target, 29 cases)

Lock and unlock:

| # | Test | Locks in |
|---|---|---|
| 1 | `testSetLockedWipesEveryPlaintextHolder` | seed rows + detail + peek + reveal + search text; `setLocked(true)`; assert `detail == nil`, `peekedID == nil`, `rows.isEmpty`, `count(for: .all) == 0` (searchMatchedRows), `revealedContent.isEmpty`, `searchText == ""`, `selectedID == nil`. THE wipe-completeness test |
| 2 | `testLockCancelsInFlightDetailLoad` | start a `loadDetail`, lock, await `detailTask`; `detail` stays nil (a late result cannot repopulate) |
| 3 | `testOnAppearWhileLockedDoesNotReload` | store has rows; locked `onAppear`; `rows` stays empty (nothing decrypts until auth) |
| 4 | `testRequestOpenWhileLockedForcesFullMode` | `quickStripMode: true` + locked → `.full` (no locked strip cells) |
| 5 | `testUnlockSuccessReloadsAndRestoresMode` | gate true: await `unlockTask`; unlocked, rows populated, `displayMode == .strip` (strip user), `onUnlock` fired once, reason == "unlock your clipboard history" |
| 6 | `testUnlockFailureStaysLockedAndEmpty` | gate false: prompted once, still locked, rows empty, `onUnlock` never fired |
| 7 | `testUnlockWithNilGateFailsClosed` | no gate injected → stays locked, no crash |
| 8 | `testUnlockNoopsWhenNotLocked` | unlocked VM: `requestUnlock` records zero prompts |
| 9 | `testSecondUnlockWhileInFlightPromptsOnce` | a held gate (continuation-based fake variant): two `requestUnlock` calls, one prompt |

Reveal:

| # | Test | Locks in |
|---|---|---|
| 10 | `testRevealAuthPassStoresPlaintext` | gate true: `revealedContent[id]` == the secret text; reason == "reveal a stored credential" |
| 11 | `testRevealAuthFailStoresNothing` | gate false: prompted once, dict empty (auth-fail → no decrypt; the gate precedes the query in control flow, asserted by outcome + the recorded prompt) |
| 12 | `testRevealNonSecretRowNoPromptNoEntry` | a plain text row: zero prompts, dict empty (the shape guard) |
| 13 | `testHideRevealIsInstantAndUnprompted` | reveal (1 prompt) then toggle off: dict empty, still 1 prompt total |
| 14 | `testRevealWithoutGateRequirementSkipsPrompt` | `requireTouchIDForCredentials: false`: dict populated, zero prompts |
| 15 | `testPanelDidHideClearsRevealed` | the ux #8 re-mask-on-close rule |
| 16 | `testRevealWhileLockedNoops` | locked VM: zero prompts, dict empty |
| 17 | `testReloadPrunesRevealedForDepartedRows` | reveal, delete the row from the store, `reload()`: dict empty (no orphaned plaintext past a TTL/delete) |

Display shims:

| # | Test | Locks in |
|---|---|---|
| 18 | `testMaskedDisplayRevealedTextWins` | credential row + `revealedText` → `.text(revealed)` |
| 19 | `testRecordingMaskTrumpsReveal` | `isMasked: true` + `revealedText` → `.masked`, both shims (a revealed secret still hides from a recording) |
| 20 | `testDetailDisplayRevealedTextWins` | masked `ItemDetail` + `revealedText` → `.text(revealed)` |

Gated paste:

| # | Test | Locks in |
|---|---|---|
| 21 | `testCredentialPasteGatePassFiresOnPaste` | gate true: await `pasteGateTask`; `onPaste` hit once; reason == "paste a stored credential" |
| 22 | `testCredentialPasteGateFailDoesNotPaste` | gate false: prompted, `onPaste` never fired |
| 23 | `testNonSecretPasteUnprompted` | plain row: zero prompts, `onPaste` fired synchronously (today's behavior byte-identical) |
| 24 | `testGateOffPastesCredentialUnprompted` | `requireTouchIDForCredentials: false`: no prompt, paste fires |
| 25 | `testRevealedCredentialPastesWithoutSecondPrompt` | reveal (1 prompt), then paste: still 1 prompt, `onPaste` fired (the revealed grant covers the session) |

Idle auto-lock:

| # | Test | Locks in |
|---|---|---|
| 26 | `testPanelDidHideArmsIdleLockAtConfiguredDate` | scheduler spy receives exactly `now() + idleLockSeconds` |
| 27 | `testIdleLockZeroArmsNothing` | `idleLockSeconds: 0` (the Never tag) schedules nothing |
| 28 | `testOnAppearCancelsPendingIdleLock` | hide then open: the spy's handle is cancelled (release-cancels) |
| 29 | `testIdleFireInvokesOnIdleLock` | spy fire → the `onIdleLock` callback runs (the app side wires it to `lockNow(false)`, review-verified) |

Suite count: 255 → **≈291** (7 + 29 = 36 new). The exact figure may shift by a case
during implementation; green is the bar. One expected ripple: audit the existing VM
paste tests for any that paste a secret-shaped row under default settings (none
found at HEAD; if one appears, inject `FakeAuthGate(result: true)`).

### Verified by review / manual check, not unit test

- **`SystemAuthGate` against real LocalAuthentication**: cannot run headless. Live
  checklist (user-driven, per the standing preference; ask before any
  `copynest-ui-automation` pass, and note the system auth sheet cannot be
  screenshotted or driven by automation anyway):
  1. Security → "Require Touch ID to open" on → ⌥⌘V shows the lock screen, the
     system prompt appears, Touch ID opens the history; Cancel keeps the lock
     screen; the password fallback works.
  2. A credential row's eye → Touch ID → plaintext shows inline; close and reopen
     the panel → masked again. ⌘R does the same on the selected row.
  3. ⌃⌥⌘L with the panel closed, then ⌥⌘V → locked even with the open-toggle off.
  4. ↩ on a credential prompts before pasting; a just-revealed one does not.
- **The AppDelegate wiring** (lockNow order, the locked open branches, the
  auto-prompt, the gated rebuild, `onUnlock`/`onIdleLock`, the observer cleanup):
  review-verified, matching fix-01/02/03 precedent; the logic lives in the VM/Core
  and is unit-tested there.
- **Zero Swift 6 warnings** after the Step 6 cleanup: `swift build` output checked.

## Done-criteria checklist

Restated from `feature-05-lock-touchid-panic.md` "Done when", plus the steps it names:

- [ ] **Panel opens locked when the flag is on and unlocks with Touch ID.**
      *Verify:* HistoryPanelLockTests 3-9 (locked open, fail-closed, unlock reload +
      mode restore) + live check 1.
- [ ] **A credential row reveals only after Touch ID and re-masks on close.**
      *Verify:* HistoryQueryRevealTests 1-7 (the gated read), HistoryPanelLockTests
      10-17 (auth-fail → no decrypt, pass → revealed, hide → cleared) and 18-20
      (render routing) + live check 2.
- [ ] **The panic hotkey wipes in-memory plaintext and forces re-auth.**
      *Verify:* HistoryPanelLockTests 1-2 (the wipe), the lockNow sequence review
      (flag → hide → VM wipe → index wipe; index wipe itself is feature-03's
      tested `wipe()`), live check 3. The ⌃⌥⌘L binding is registered globally and
      rebindable (review + Keyboard tab).
- [ ] **Idle auto-lock enforces `idleLockSeconds`** (the light plan's step 4).
      *Verify:* HistoryPanelLockTests 26-29.
- [ ] **`lockNow` purges the in-memory plaintext LRU and the FTS5 index, and the
      wipe list includes ui-05's `detail`/`peekedID`** (the light plan's explicit
      note). *Verify:* test 1 asserts both, plus rows/search/reveal state.
- [ ] **Touch-ID-gated credential paste** (the infra-02 deferral, closed here).
      *Verify:* HistoryPanelLockTests 21-25 + live check 4.
- [ ] **The feature-04 Sendable cleanup**: zero warnings in `swift build`.
- [ ] **`swift build` and `swift test` green (≈291).**

## Risks / open questions

1. **The bypass read is not compiler-gated.** Anyone can call
   `revealContentBypassingMask` without auth. Mitigations are real but human: the
   name, the contract comment, one call site, and tests 10-11 locking the VM's
   ordering. An auth-token parameter was considered and rejected: any Core-minted
   token is forgeable by Core-adjacent code anyway, so it would add ceremony, not
   protection. Flag every new caller in review.
2. **The ocrTask race, accepted.** A panic during an in-flight Vision recognition
   leaves image bytes + recognized text in that task's memory until it returns.
   No index leak is possible (`SearchIndex.add` no-ops once wiped; a post-unlock
   rebuild re-derives from gated reads), the `attachOCRText` write is
   encrypted-at-rest behind the expiry gate, and cancellation could not reclaim
   the memory mid-call. Severity: low; documented rather than half-fixed.
3. **Gated paste changes shipped behavior.** Credentials pasted frictionlessly
   until now; with the default-on flag, ↩ on a secret now prompts. This is what
   the toggle's label promises and what infra-02 deferred here, but it is the one
   user-visible friction added by this plan; flagged for the review pass and the
   user live check.
4. **Auto-prompt UX.** ⌥⌘V on a locked panel immediately raises the system sheet.
   Cancel leaves the lock screen with a working Unlock button, ⎋/click-away still
   dismisses. If the immediate prompt feels aggressive in the live pass, dropping
   the auto-call (button-only) is a one-line change.
5. **A Mac with no login password**: `evaluatePolicy` fails, the panel stays
   locked while the toggle is on. Deliberate (fail-closed); the ungated Settings
   window is the escape hatch. Same for a broken biometry stack.
6. **Index lifetime edges.** Enabling `requireTouchIDOnOpen` mid-session leaves an
   already-built index in memory until the next lock (next launch is gated); an
   ungated launch whose panel is never opened keeps the launch-built index until
   lock/quit. Both are the pre-existing feature-03 exposure class, now strictly
   smaller; noted, not fixed.
7. **`unlockTask` self-clearing via `defer`** means tests must capture the handle
   before awaiting (`let t = vm.unlockTask; await t?.value`), the same discipline
   the search tests already use for `searchTask`.
8. **Heap zeroization is not promised** (Swift/SQLite do not scrub freed pages);
   "wiped" means unreferenced and unqueryable. Same accepted residual as ui-05 and
   feature-03, restated so the review does not rediscover it.

---
*Generated: 2026-06-13*
*Based: docs/plan/feature-05-lock-touchid-panic.md, docs/plan/PROGRESS.md (ui-05 detail-retention nit, feature-03 wipe hand-off + index invariants, fix-03 determinism seams + panelDidHide semantics, feature-04 Sendable-cleanup parking, infra-02 gated-paste deferral), docs/feature-implementation.md §6, docs/ui-design.md §9, docs/ui/ux-design.html #8 #9, docs/design.md §6.4/§6.5, CLAUDE.md §5/§6/§7, source at HEAD 55f9f9f: Sources/CopyNestApp/AppDelegate.swift, Sources/CopyNestCore/Models/Settings.swift, Sources/CopyNestCore/Storage/HistoryQuery.swift, Sources/CopyNestCore/Capture/CaptureCoordinator.swift, Sources/CopyNestUI/Panel/{HistoryPanelViewModel,HistoryPanelView,HistoryRowView,DetailPaneView,PanelWindow,QuickStripView}.swift, Sources/CopyNestUI/Hotkey/GlobalHotkey.swift, Sources/CopyNestUI/Settings/SettingsView.swift, Tests/CopyNestUITests/{HistoryPanelViewModelTests,HistoryPanelSearchTests,HistoryPanelExpiryReloadTests}.swift (harness + fake patterns); format model: feature-03-fts5-search-detailed.md and feature-09-ocr-image-text-detailed.md*
*Prompt: Expand the feature-05 light plan into an implementation-ready plan: an AuthGating seam in Core/Security (deviceOwnerAuthentication, fresh LAContext per call, fail-closed), a locked-panel state machine (VM isLocked + app mustAuthenticateOnOpen, locked-implies-wiped via setLocked, LockView always in full mode, auth-gated reload and index rebuild), the one sanctioned mask-bypass read revealContentBypassingMask (sixth notExpiredCondition carrier) behind an inline eye/⌘R reveal with a revealedContent dict cleared on hide and pruned on reload, Touch-ID-gated credential paste through a requestPaste funnel, the ⌃⌥⌘L panic hotkey + lockNow(forceReauthOnNextOpen:) with the exact wipe list and the ocrTask race analyzed safe, idle auto-lock armed on hide via the fix-03 scheduler seam, the KeyboardTab panic Recorder, the restoreAccessoryPolicyWhenSettingsCloses Sendable cleanup, and a 36-case test plan growing the suite from 255 to ≈291.*
