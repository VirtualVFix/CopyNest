# AppleScript / System Events recipes for CopyNest

Copy-paste building blocks for driving the live app. All assume the host process
has Accessibility permission (see the skill's prerequisite section). After each
action, take a screenshot and read it.

## Find the app and its windows

```bash
# Is CopyNest running?
osascript -e 'tell application "System Events" to (name of processes) contains "CopyNest"'

# List CopyNest's windows (a menu-bar agent often has none until you open the panel):
osascript -e 'tell application "System Events" to tell process "CopyNest" to get name of windows'
```

## Menu-bar status item

CopyNest's UI hangs off an `NSStatusItem`. In System Events the system status
bar is `menu bar 2` (the app menu is `menu bar 1`). Index may shift if there are
multiple status items; screenshot to confirm which one is CopyNest's.

```bash
# Click the first status item of the system menu bar belonging to CopyNest:
osascript <<'EOF'
tell application "System Events"
  tell process "CopyNest"
    click menu bar item 1 of menu bar 2
  end tell
end tell
EOF
```

If that can't address it (some custom status items don't expose a menu bar item
to AX), fall back to clicking by coordinate: screenshot the menu bar, read the
image to find the icon's x,y, then `cliclick c:<x>,<y>`.

## Typing and editing text

```bash
# Type literal text into the focused control:
osascript -e 'tell application "System Events" to keystroke "search query"'

# Select-all then replace:
osascript -e 'tell application "System Events" to keystroke "a" using command down'
osascript -e 'tell application "System Events" to keystroke "new text"'
```

## Key presses and shortcuts

```bash
# Modifier shortcut (⌥⌘V show-history):
osascript -e 'tell application "System Events" to keystroke "v" using {option down, command down}'

# Plain keys by key code:
#   Return 36 · Tab 48 · Escape 53 · Space 49
#   Arrows: ↑126 ↓125 ←123 →124 · Delete 51
osascript -e 'tell application "System Events" to key code 125'   # arrow down
osascript -e 'tell application "System Events" to key code 36'    # return
```

## Clicking a button / row by accessibility label

Once a CopyNest window/popover is open, you can address controls by role and
label if the SwiftUI views expose accessibility labels/identifiers:

```bash
osascript <<'EOF'
tell application "System Events"
  tell process "CopyNest"
    tell window 1
      click button "Settings"
    end tell
  end tell
end tell
EOF
```

If a control isn't reachable by label (common with custom SwiftUI rows), use a
screenshot + coordinate click (`cliclick`) or the `peekaboo` accessibility tree.

## Seeding the pasteboard for a test

To make a known item appear in history, put text on the clipboard, then trigger
a capture poll by waiting a moment:

```bash
printf 'hello-from-test' | pbcopy
sleep 1   # let the changeCount poll pick it up
```

For secret-handling tests, set a concealed marker so you can verify CopyNest
*skips* it. This writes the nspasteboard concealed type alongside the string:

```bash
osascript <<'EOF'
set the clipboard to "should-be-skipped"
EOF
# (Setting org.nspasteboard.ConcealedType requires an NSPasteboard write from
#  code; for a quick manual check, copy from a password manager instead, which
#  sets the marker for you.)
```

## Clean up

```bash
osascript -e 'tell application "CopyNest" to quit'   # if it accepts quit
# or:
pkill -x CopyNest
```

Don't leave a debug build of a clipboard manager running against the user's real
pasteboard after a test. Quit it when done.
