---
name: copynest-ui-automation
description: >-
  Build, launch, and drive the live CopyNest macOS app to verify UI behaviour —
  click buttons, type text, emulate key presses and shortcuts, click the menu-bar
  status item, then capture screenshots and read them back for visual analysis.
  Use this whenever the user asks to "run the app", "build and launch it", "click
  the button / menu bar", "type into the field", "press the shortcut", "take a
  screenshot", "show me what it looks like", or to confirm a change actually works
  in the real UI (not just unit tests). This drives a real GUI session and needs
  Accessibility + Screen Recording permission — check that first.
---

# Driving and screenshotting the live CopyNest app

Use this to answer "does it actually work / look right when running", which unit
tests can't. The loop is always: **act → screenshot → read the screenshot →
verify → repeat.** You are the eyes; the screenshot is how you see.

## Prerequisite: permissions (check before anything else)

Driving another app's UI and screenshotting it needs macOS to trust the host
process (the terminal or Claude Code app running these commands):

- **Accessibility** — System Settings → Privacy & Security → Accessibility.
  Required for `System Events` to click/type into CopyNest.
- **Screen Recording** — System Settings → Privacy & Security → Screen
  Recording. Required for `screencapture` to capture another app's window.

If these aren't granted, `osascript` clicks silently no-op and screenshots come
back black or desktop-only. If a command produces nothing or a blank image, stop
and ask the user to grant the permission rather than retrying. You cannot grant
it yourself.

This is also why this skill may not work from a headless subagent — it needs a
real logged-in GUI session.

## Build and launch the real app

Pick the command by what you need:

| Goal | Command | Notes |
|---|---|---|
| Fast compile-and-launch smoke run | `make run` | Unbundled `swift run CopyNestApp`. **No** Info.plist / `LSUIElement` / sandbox, so it does **not** behave as a real menu-bar agent. Fine for a quick "does it boot". |
| Compile-check the signed app target | `make xcbuild` | Builds via the Xcode project with signing off. Verifies `project.yml`; does not leave a launchable `.app` in a predictable place. |
| A real, launchable `.app` (menu bar, sandbox, entitlements) | see below | This is what you want for genuine UI testing. |

Build a launchable app bundle:

```bash
make project   # if this fails with "Permission denied", run: sh scripts/generate-project.sh
xcodebuild -project CopyNest.xcodeproj -scheme CopyNest \
  -configuration Debug -derivedDataPath build \
  CODE_SIGNING_ALLOWED=NO build
open build/Build/Products/Debug/CopyNest.app
```

CopyNest is a menu-bar agent (`LSUIElement`), so on launch expect **no dock icon
and no window** — just a status item in the system menu bar. That's correct, not
a failure. You interact with it via the status item and the popover/panel it
opens.

Safety: you're driving the real app against the real pasteboard and history.
Don't run destructive actions (clear history, delete) unless that's the thing
under test. Prefer launching with any available test/in-memory mode.

## The history panel is invisible to screenshots by default

This is the single biggest gotcha and it will waste your time if you don't know
it. The history panel (`PanelWindow`) sets `NSWindow.sharingType = .none` so it's
excluded from screen capture — a deliberate security feature (design §6.5).
`screencapture` of the panel, even with the panel demonstrably open, returns only
whatever is *behind* it. The panel never appears in the image. Two ways to deal
with it:

**Option A — enable the debug capture opt-in (preferred for visual checks).**
There's an off-by-default, `#if DEBUG`-only switch (`ScreenCapturePolicy`) that
flips the panel to `.readOnly` so screenshots work. Launch the debug build with
it on:

```bash
open build/Build/Products/Debug/CopyNest.app --args -CopyNestDebugAllowScreenCapture YES
# or, persistently:
defaults write ai.copynest.CopyNest CopyNestDebugAllowScreenCapture -bool YES
# or via env for an unbundled run:
COPYNEST_DEBUG_ALLOW_SCREEN_CAPTURE=1 swift run CopyNestApp
```

With this on, `screencapture` images the panel normally. It only works in debug
builds; a release build always refuses (by design). Turn it off when done:
`defaults delete ai.copynest.CopyNest CopyNestDebugAllowScreenCapture`.

**Option B — read the accessibility tree instead of pixels.** When you can't or
shouldn't enable the opt-in, dump the panel's AX tree to inspect its contents
(rows, source apps, counts, footer). This is the only way to "see" the panel in a
release build:

```bash
osascript <<'EOF'
tell application "System Events" to tell process "CopyNest"
  set frontmost to true   -- panel closes on click-away; keep it key or it vanishes
  get entire contents of window 1
end tell
EOF
```

Note: the panel closes on click-away (it overrides `resignKey()` to dismiss when key
moves to a window that isn't the panel or its own popover). `hidesOnDeactivate` is
`false` now, so the old "ghosts back in with Settings" behavior is gone — but any
capture/inspection must still keep the panel key (the `set frontmost to true` above),
because clicking elsewhere now dismisses it on purpose.

## The core loop

### Screenshot, then read it

```bash
screencapture -x -o /tmp/copynest-shot.png        # whole screen, no sound
```

Then **Read `/tmp/copynest-shot.png`** with the Read tool — that's how you
actually see the result. Always read the image back and describe what's on
screen before deciding the next action. Don't assume a click worked; confirm it.

Capture a specific window instead of the whole screen when you can — it's
clearer and avoids leaking unrelated desktop content into the image:

```bash
# Interactive window pick (user clicks the window):
screencapture -w -x /tmp/copynest-shot.png
# A fixed region x,y,width,height:
screencapture -x -R 900,40,520,640 /tmp/copynest-panel.png
```

Use a fresh filename per step (e.g. `/tmp/copynest-step-3.png`) so reads don't
collide and you can compare before/after.

### Click, type, press keys

Built-in `osascript` + System Events covers most of it. Full copy-paste recipes
are in `references/applescript-recipes.md`; the essentials:

```bash
# Click the CopyNest status item in the system menu bar:
osascript -e 'tell application "System Events" to tell process "CopyNest" to click menu bar item 1 of menu bar 2'

# Type text into the focused field:
osascript -e 'tell application "System Events" to keystroke "hello"'

# Press a shortcut — e.g. the ⌥⌘V show-history hotkey:
osascript -e 'tell application "System Events" to keystroke "v" using {option down, command down}'

# Press a non-character key (Return = key code 36, Escape = 53):
osascript -e 'tell application "System Events" to key code 36'
```

After each action, screenshot and read. That feedback step is the whole point.

## Tool tiers

Start with built-ins; they need no install. Reach for the upgrades only when
built-ins can't do the job (e.g. clicking a specific row in a popover where you
have pixel coordinates but no accessibility path).

| Tier | Tools | When |
|---|---|---|
| Built-in (always available) | `screencapture`, `osascript` (System Events) | Default. Status item, menu items, typing, shortcuts, full/region/window screenshots. |
| Coordinate input | `cliclick` (`brew install cliclick`) | Click/drag/type at exact x,y when AppleScript can't address the element. Pair with a screenshot to find coordinates. |
| AX-aware automation + vision | `peekaboo` (`brew install peekaboo`, see github.com/steipete/peekaboo) | Best for menu-bar / popover UI: reads the accessibility tree, clicks elements by role/label, and screenshots in one tool. Use if installed; worth installing for heavy UI work. |

If you install a tool, tell the user and note it; don't silently add a brew
dependency to their machine without saying so.

## Always quit the app when you finish

This is not optional. CopyNest is a clipboard manager: a debug build left running
keeps polling the user's real pasteboard, holds the menu-bar status item, and (if
you enabled the capture opt-in) leaves a window that's no longer screen-capture
protected. Whenever you launched or relaunched it during a task, quit every
instance before you report back, including after a failure or an early exit:

```bash
osascript -e 'tell application "CopyNest" to quit' 2>/dev/null
pkill -x CopyNest 2>/dev/null   # fallback if it won't quit cleanly
pgrep -x CopyNest && echo "still running" || echo "CopyNest stopped"
```

If you set the capture flag via `defaults` (not just a launch arg), also clear it:
`defaults delete ai.copynest.CopyNest CopyNestDebugAllowScreenCapture`. A launch
argument (`open ... --args`) is process-scoped, so quitting is enough. Confirm the
process is gone, then write your report.

### Never leave state in the user's real defaults

CopyNest reads its settings from the `ai.copynest.CopyNest` domain (and `CopyNestApp`
for an unbundled `swift run`). A persistent `defaults write` here is the user's real
configuration — a past pass left `{"quickStripMode":true}` and the debug capture flag
behind, which silently changed how ⌥⌘V behaved for the user. Don't do that.

- **Prefer process-scoped seeding.** Pass settings as launch args (`open … --args -Key
  Value`) or env vars; they vanish when the process quits. This is the default.
- **If you must `defaults write`, snapshot and restore.** Before the first write, back up
  the domain; restore it on exit, including on failure or early return:

```bash
defaults export ai.copynest.CopyNest /tmp/cn-defaults-backup.plist 2>/dev/null
# ... run the pass ...
defaults import ai.copynest.CopyNest /tmp/cn-defaults-backup.plist   # in teardown, always
```

- **Always** clear the debug capture flag in teardown (it weakens screen-capture
  protection): `defaults delete ai.copynest.CopyNest CopyNestDebugAllowScreenCapture`.
- Check the unbundled `CopyNestApp` domain too if you ran `swift run`.

## Reporting back

When verifying a change: state what you launched, the exact actions, and what
the screenshots showed, good and bad. If a step was permission-blocked or the
status item couldn't be reached, say so plainly. Don't claim the UI works from a
build succeeding; claim it from a screenshot you read. Confirm you quit the app
(see above) as the last line of your report.
