# UI 14 · Capture-animation by category

**Track:** UI  **Order:** 14  **Status:** Done* (2026-06-28; `captureAnimationCategories: Set<PrimaryType>` default all-on under the master switch, pure `shouldAnimateCapture(for:)`, escalated-type `onCapture` seam, same-visual rule — category never reaches `MenuBarController`; 758 tests green, reviewed approve; user live UI pass pending)  **Depends on:** U1 (settings foundation), U8 (menu-bar icon states + `pulseCapture`), the capture-commit hook (`CaptureCoordinator.onCapture` → `AppDelegate.handleCaptureCommitted`)

## Goal

Let the user choose WHICH kinds of clip make the menu-bar icon pulse on copy, instead
of the single all-or-nothing `captureAnimationEnabled` toggle. So a user can keep the
pulse for text and images but silence it for credentials (don't visually announce that
a password was just copied), or the reverse. The existing master toggle stays as the
on/off; the per-category choice refines it. Animation is the only thing gated: the
header count and the open panel still update for every capture, exactly as today.

## Steps

1. **Core setting.** Add `captureAnimationCategories: Set<PrimaryType>` to `AppSettings`,
   default = all cases. Decode with `decodeIfPresent ?? fallback` so a pre-feature blob
   loads as all-on (matches today's "pulse on every capture when enabled"). Append it to
   the positional init (defaulted, source-compatible, like `captureClipboardImages`) and
   to `.default`. Follows the `categoryTTLs` precedent: a `PrimaryType`-keyed collection
   with forward-compatible decode.
2. **Carry the category to the UI hook.** Change `CaptureCoordinator.CaptureHandler` from
   `@Sendable () -> Void` to `@Sendable (PrimaryType) -> Void`. Pass `primary` at the
   dedup-bump call site and `item.primaryType` at the insert call site (both already in
   scope in `handle`).
3. **Gate the pulse.** `AppDelegate.handleCaptureCommitted(category:)` pulses only when
   `settings.captureAnimationEnabled && settings.captureAnimationCategories.contains(category)`.
   The panel/count refresh stays unconditional (same split as today: only the animation
   is gated).
4. **Settings UI.** In `GeneralTab`, under "Animate menu-bar icon on copy", show a
   per-category checklist (one toggle per `PrimaryType`: "Text", "Images", "Credentials",
   …) that is inert/dimmed when the master toggle is off. Mirror the `CategoryTTLRow`
   pattern. Factor the `PrimaryType` → display-name mapping into one shared helper so the
   TTL list, the Sync list, and this list stop hardcoding the same labels three times.
5. **Persist + react.** Writes route through the existing `update(settings:)` →
   `coordinator.updateSettings` path; no new plumbing. The gate reads `self.settings`
   live, so a change takes effect on the next capture with no relaunch.

## Needs

No new permission, entitlement, or OS API. One new persisted field
(`captureAnimationCategories`). Metadata only: the gate sees the clip's `PrimaryType`,
never its content, and nothing new is logged (consistent with CLAUDE.md §6 telemetry).

## Find the detail

- detailed plan: `docs/plan/ui-14-capture-animation-by-category-detailed.md` (pending; expand before implementation)
- `docs/ui-design.md` §8 (Settings) and the menu-bar icon section
- code: `Models/Settings.swift` (`captureAnimationEnabled`, `categoryTTLs` precedent),
  `Capture/CaptureCoordinator.swift` (`CaptureHandler`, the two `onCapture?()` sites),
  `MenuBar/MenuBarController.swift` (`pulseCapture`),
  `App/AppDelegate.swift` (`handleCaptureCommitted`),
  `Settings/SettingsView.swift` (`GeneralTab`, `CategoryTTLRow`, `ttlBinding(for:)`)

## Logging (feature-16)

- This is a settings change, so feature-16's single `changeMessages` observer at
  `AppDelegate.update(settings:)` logs the toggle automatically. No new logging
  wiring.
- It DOES add a new `AppSettings` field (`captureAnimationCategories`), so add
  that field to `AppSettings.changeMessages(since:)` (one metadata-only `Setting
  changed: …` line per edit) and update the field-count tripwire test, or the
  "every field is covered" guard fails.
- Metadata only: the line names the setting and its new value (the animated
  category set), never any clip content.

## Done when

- A per-category list appears under the animation toggle; unchecking a category stops the
  icon pulsing for that kind while the others still pulse.
- The master toggle still turns the whole animation off; with it off the per-category
  list is inert.
- Silencing `.credential` means copying a password updates the count + panel but does NOT
  pulse the icon.
- A pre-feature settings blob loads with every category animating (no behavior change for
  existing users).
- `captureAnimationCategories` round-trips through `SettingsStore`; `swift build` and
  `swift test` green, with a coordinator test asserting `onCapture` carries the right
  `PrimaryType` and a gate test for the credential-silenced case.
