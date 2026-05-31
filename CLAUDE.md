# CLAUDE.md

Guidance for AI assistants (Claude Code and others) working in this repository.

> **Read this first.** This file describes both the **current state** of the
> repository and the **agreed conventions** the project is built around. Sections
> are explicitly labelled. Do not invent build commands, files, or APIs that are
> not present — if something is described as *planned* or *convention*, treat it
> as the target to build toward, not as existing behaviour.

---

## 1. What CopyNest is

**CopyNest** is a **secure clipboard manager for macOS**.

The name encodes the product promise (from `README.md`):

> **C**opy **O**nce · **P**ast**e** **Y**our **N**eeds · **S**ecure and **T**rust

In plain terms: a menu-bar utility that keeps a searchable history of what the
user copies, lets them paste any earlier item, and treats clipboard contents as
**sensitive data by default** — never silently leaking passwords, tokens, or
other secrets.

Security and trust are not features bolted on later; they are the reason the
product exists. Every design decision should be evaluated against "does this
keep the user's clipboard private and under their control?"

---

## 2. Current repository state (factual)

As of the latest commit, the repository is effectively **greenfield**:

```
.
├── LICENSE      # GNU GPL (full text)
└── README.md    # Name + tagline only
```

- There is **no application source code, build system, or test suite yet.**
- There is **no Xcode project, Swift Package, `Package.swift`, or `.xcodeproj`.**
- Branches: `main` (stable) and feature branches such as
  `claude/claude-md-docs-uPuLL` (the current docs branch).

**Implication for assistants:** when asked to "run the build" or "run tests",
there is currently nothing to run. Say so plainly rather than fabricating
output. Most early work will be *creating* the structure described below.

---

## 3. Recommended technology stack (convention)

Because CopyNest is a native macOS clipboard utility, the recommended stack is:

| Concern            | Choice                                  | Why |
|--------------------|-----------------------------------------|-----|
| Language           | **Swift** (latest stable)               | First-class access to AppKit clipboard APIs; native, no runtime to ship. |
| UI                 | **SwiftUI** + `MenuBarExtra`            | `MenuBarExtra` (macOS 13+) is the idiomatic way to build menu-bar apps. |
| Clipboard access   | **AppKit `NSPasteboard`**               | The only supported clipboard API on macOS; SwiftUI has no equivalent. |
| Build / project    | **Xcode project** or **Swift Package**  | Pick one and stay consistent; Xcode project is simplest for an app target. |
| Persistence        | **SwiftData** (macOS 14+) or **SQLite** | Local history store; must be encrypted at rest (see §6). |
| Secrets            | **Keychain Services**                   | Store the history-encryption key / any credentials in the Keychain, never in plist or UserDefaults. |
| Global hotkey      | Carbon `RegisterEventHotKey` or a small package | For a "show history" shortcut; sandbox-friendly. |
| Tests              | **Swift Testing** / **XCTest**          | Unit-test the pasteboard-filtering and storage logic. |

> If the project owner has already chosen a different stack, the actual code
> wins — update this section to match reality rather than forcing the above.

---

## 4. Planned repository structure (convention)

Aim for a clear separation between clipboard capture, storage, and UI so the
security-critical filtering logic can be unit-tested in isolation:

```
CopyNest/
├── CopyNest.xcodeproj            # or Package.swift
├── CopyNest/
│   ├── App/                      # @main entry, MenuBarExtra, app lifecycle
│   ├── Clipboard/                # NSPasteboard polling, sensitivity filtering
│   ├── Storage/                  # encrypted history store (SwiftData/SQLite)
│   ├── Security/                 # Keychain wrapper, encryption helpers
│   ├── Features/                 # search, pinning, paste-stack, settings
│   └── Resources/                # assets, Info.plist, entitlements
├── CopyNestTests/                # unit tests (filtering, storage, crypto)
└── docs/                         # design notes, security model
```

Keep `Clipboard/` and `Security/` free of UI imports so they remain testable
and auditable.

---

## 5. Supported macOS versions (important — read carefully)

Clipboard APIs and the menu-bar UI surface differ across releases, so the
**deployment target is a deliberate, security-relevant choice.**

### macOS landscape as of mid-2026
- **macOS 26 "Tahoe"** — current major release (announced Jun 2025, shipped
  Sep 2025). Introduces the "Liquid Glass" design language. **This is the last
  macOS release to support Intel Macs**; future releases are Apple-silicon only.
- **macOS 15 "Sequoia"** — previous release, still receiving security updates.
- **macOS 14 "Sonoma"** — receives security updates (Apple supports current + 2
  prior majors).

### Deployment target (actual)
- **The project targets macOS 15 (Sequoia).** This is pinned in two places that
  must stay in sync: `Package.swift` declares `.macOS(.v15)`, and `project.yml`
  sets `deploymentTarget.macOS: "15.0"`. macOS 15 is one major below the current
  release (macOS 26 "Tahoe", shipped Sep 2025), so it still covers the realistic
  install base while giving access to `MenuBarExtra` (13+), SwiftData (14+), and
  the macOS 15.4+ pasteboard-privacy detect APIs that are central to this app
  (see the warning below).
- **Raising the floor to macOS 26** would make the Tahoe pasteboard-privacy APIs
  unconditionally available, but drops every Sequoia/Sonoma user. Treat it as a
  deliberate product decision, not a default.
- **Lowering for a wider base**: macOS 14 (Sonoma) still has SwiftData; macOS 13
  (Ventura) is the practical floor for `MenuBarExtra` but loses SwiftData. Either
  requires changing both `Package.swift` and `project.yml`.

### ⚠️ Pasteboard privacy protection (macOS 15.4+ / 26 Tahoe) — critical
This is the single most important platform change for a clipboard manager:

- Starting with the preview in **macOS 15.4** and rolling out in **macOS 26
  Tahoe**, **reading the general pasteboard programmatically can trigger a user
  permission prompt**. Users control access **per app** via
  `NSPasteboard.accessBehavior` (always allow / ask / never).
- Apple added **detect APIs** (`detectPatterns`, `detectValues`, and type
  detection on `NSPasteboard`/`NSPasteboardItem`) that let you inspect **what
  kinds of data** are present **without reading contents** and without tripping
  the alert. **Always detect first; only read contents when you actually intend
  to store/show an item the user wants.**
- Combine detection with the sensitivity markers in §6: detect types, skip
  concealed/transient items, and only then read.
- Adopt early for testing via:
  `defaults write <bundle-id> EnablePasteboardPrivacyDeveloperPreview -bool yes`.
- A clipboard manager that naively polls and reads on every `changeCount` tick
  will spam permission prompts on modern macOS — design around detect-then-read
  from day one.

### Version-specific aspects to keep in mind
- **`MenuBarExtra`** requires macOS 13+. Below that you must fall back to
  `NSStatusItem` directly — avoid unless a lower target is a hard requirement.
- **SwiftData** requires macOS 14+. If you must support macOS 13, use SQLite or
  Core Data for the history store instead.
- **Liquid Glass (macOS 26)**: validate that any custom menu-bar / popover
  styling reads correctly under the new material; don't hard-code colours that
  assume the pre-Tahoe appearance. Always respect Dark Mode and Increase
  Contrast.
- **Apple-silicon vs Intel**: until you drop macOS 26 support you still run on
  Intel; build/test **Universal (arm64 + x86_64)**. Plan for an
  Apple-silicon-only future once Intel support is dropped upstream.
- **Always pin and document the `MACOSX_DEPLOYMENT_TARGET`** in the build
  settings, and gate any newer-than-target API behind `if #available(...)`.

---

## 6. Clipboard & security conventions (the core of the product)

This is the most important section. Get this wrong and the app leaks secrets.

### Respect the community pasteboard conventions ([nspasteboard.org](https://nspasteboard.org))
Before storing **any** clipboard item in history, check for these marker types
on the `NSPasteboard` and **skip the item entirely** if present:

- `org.nspasteboard.ConcealedType` — sensitive content (passwords from password
  managers, etc.). **Never store.**
- `org.nspasteboard.TransientType` — temporary content not meant to persist.
- `org.nspasteboard.AutoGeneratedType` — machine-generated, not a user copy.
- Apple's native `NSPasteboard.PasteboardType.transient`.

```swift
let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

func shouldStore(_ pasteboard: NSPasteboard) -> Bool {
    let types = pasteboard.types ?? []
    if types.contains(concealed) { return false }
    if types.contains(transient) { return false }
    if types.contains(.transient) { return false }
    return true
}
```

When CopyNest *itself* puts sensitive data back on the pasteboard (e.g. a pinned
secret), it should also set `org.nspasteboard.ConcealedType` so other clipboard
managers don't capture it.

### Additional security rules
- **Encrypt history at rest.** The on-disk store must be encrypted; keep the key
  in the **Keychain**, not in UserDefaults/plist.
- **Concealed-by-default mindset.** Provide a per-app/per-source ignore list and
  auto-expiry for stored items; default to conservative retention.
- **Auto-clear and auto-expiry.** Support clearing history and time-based
  expiry; never retain secrets indefinitely without user intent.
- **No telemetry of clipboard contents — ever.** Clipboard data must never leave
  the device. Any analytics must exclude content entirely.
- **Sandbox + least privilege.** Prefer the App Sandbox with only the
  entitlements actually needed. Document every entitlement and why it exists.
- **Polling note:** `NSPasteboard` has no change notification; managers poll
  `changeCount`. Poll on a timer, run the **detect** APIs and the sensitivity
  check **first** (see §5 — avoids the macOS 15.4+/Tahoe access prompt), and only
  then read contents.
- **Set `org.nspasteboard.source`** to the originating app when re-placing data,
  per the nspasteboard.org convention.

### Reference implementations to learn from
- **Maccy** (open source, GPL) — a good, well-respected model for pasteboard
  polling and sensitivity handling: <https://github.com/p0deje/Maccy>.

---

## 7. Build & development workflow (convention)

Once an Xcode project / Swift package exists, the expected commands are:

```bash
# Build (Xcode project)
xcodebuild -scheme CopyNest -configuration Debug build

# Run tests
xcodebuild -scheme CopyNest test

# Swift Package alternative
swift build
swift test
```

Until those files exist, **do not claim these commands work** — creating the
project that makes them work is itself a task. When you add the build system,
update this section with the *real* scheme/target names and any required setup
(signing, entitlements, etc.).

**Code style:**
- Follow standard Swift API Design Guidelines and idiomatic SwiftUI/AppKit.
- If `swiftformat`/`swiftlint` configs are added, run them before committing and
  document the commands here.
- Match the style of surrounding code once code exists.

---

## 8. Git & contribution workflow

- **`main`** is the stable branch. Do not commit directly to `main`.
- Develop on feature branches. The current convention seen in this repo is the
  prefixed form, e.g. `claude/<short-topic>` for assistant-driven work.
- **Push with upstream tracking:** `git push -u origin <branch-name>`.
- On transient network failures, retry with exponential backoff (2s, 4s, 8s,
  16s); up to ~4 attempts.
- Write clear, descriptive commit messages explaining the *why*.
- **Do not open a pull request unless explicitly asked.**
- Keep commits scoped; security-sensitive changes (clipboard filtering,
  encryption, entitlements) deserve their own focused commits and review.

### License
The project is licensed under the **GNU GPL** (see `LICENSE`). New source files
should carry an appropriate GPL header, and any third-party code must be
GPL-compatible.

---

## 9. Notes for AI assistants

- **Be honest about the empty repo.** Don't fabricate build output, test
  results, or file contents. If there's nothing to run, say so.
- **Security is the spec.** When in doubt on a clipboard/storage decision,
  choose the option that better protects the user's data, and call out the
  trade-off.
- **Respect the macOS version matrix** in §5 before using an API; gate
  newer-than-target APIs with `if #available`.
- **Keep this file current.** When you add the build system, real schemes,
  linters, or a chosen persistence layer, replace the corresponding *convention*
  text with the *actual* state so future sessions can trust it.
- **Minimal, faithful changes.** Match existing patterns once code exists; avoid
  large speculative refactors without being asked.
