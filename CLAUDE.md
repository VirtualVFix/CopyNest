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

> **C**opy **O**nce · **P**aste **Y**our **N**e**e**ds · **S**ecure and **T**rust
>
> *The emphasised letters spell **CopyNest**: C·o·p·y from "**C**opy **O**nce **P**aste **Y**our", then N·e·s·t from "**N**e**e**ds **S**ecure **T**rust". Keep this exact emphasis when reproducing the promise.*

In plain terms: a menu-bar utility that keeps a searchable history of what the
user copies, lets them paste any earlier item, and treats clipboard contents as
**sensitive data by default** — never silently leaking passwords, tokens, or
other secrets.

Security and trust are not features bolted on later; they are the reason the
product exists. Every design decision should be evaluated against "does this
keep the user's clipboard private and under their control?"

---

## 2. Current repository state (factual)

The project is a working **Swift Package** (`Package.swift`, swift-tools 6.0)
targeting macOS 15. It builds and tests cleanly (`swift build` / `swift test`).

```
.
├── Package.swift                 # SPM manifest: 3 targets + 2 test targets
├── project.yml                   # XcodeGen spec for the signable .app
├── Makefile                      # build / test / run / project shortcuts
├── scripts/generate-project.sh   # wraps `xcodegen generate`
├── Sources/
│   ├── CopyNestCore/             # models, capture, storage, security, classifier (no UI)
│   ├── CopyNestUI/               # SwiftUI views, NSStatusItem menu bar
│   └── CopyNestApp/              # @main executable; AppDelegate wires it together
├── Tests/
│   ├── CopyNestCoreTests/        # classifier, Luhn, crypto, capture skip paths
│   └── CopyNestUITests/
├── docs/
│   ├── design.md                 # conceptual & technical design (§0.5 = implementation status)
│   ├── ui-design.md              # UI spec: screens, interaction model, ASCII mockups, statuses
│   ├── feature-implementation.md # per-feature build sheet: permissions, App Store risk, status
│   ├── plan/                     # plan-loop files + PROGRESS.md execution ledger
│   ├── prompts/                  # plan-loop orchestration prompts
│   └── ui/                       # rendered UX demo (ux-design.html)
├── LICENSE                       # GNU GPL v3
└── README.md
```

- Dependencies: **GRDB** (SQLite store) and **KeyboardShortcuts** (global hotkey).
- Branches: `main` (stable), `dev` (integration).

**Implication for assistants:** the build and tests are real. Run them rather than
guessing. Keep capture/storage/security logic in `CopyNestCore` (no UI imports) so it
stays testable.

---

## 3. Technology stack (actual)

CopyNest is a native macOS clipboard utility. The stack in use:

| Concern            | Choice                                  | Why |
|--------------------|-----------------------------------------|-----|
| Language           | **Swift 6** (strict concurrency)        | First-class access to AppKit clipboard APIs; native, no runtime to ship. |
| UI                 | **SwiftUI** + `NSStatusItem`            | Menu bar via an `NSStatusItem` controller (`MenuBarController`), not `MenuBarExtra`. |
| Clipboard access   | **AppKit `NSPasteboard`**               | The only supported clipboard API on macOS; SwiftUI has no equivalent. |
| Build / project    | **Swift Package** + XcodeGen            | SPM owns the libraries and tests; `project.yml` (XcodeGen) wraps the app into a signable `.app`. |
| Persistence        | **GRDB** (SQLite)                       | Local history store via `ClipStore`. Payloads encrypted at rest (see §6). |
| Secrets            | **Keychain Services**                   | Master encryption key in the Keychain (`MasterKeyStore`), never in plist or UserDefaults. |
| Global hotkey      | **KeyboardShortcuts** package           | Sindre Sorhus's package; drives the ⌥⌘V "show history" shortcut. Sandbox-friendly. |
| Tests              | **XCTest** (+ Swift Testing)            | Unit-test the pasteboard-filtering, storage, and crypto logic. |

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
- **Status in this codebase:** `CaptureCoordinator` checks the type list first
  (markers, the frontmost-sampled denied-source arm, and the classifier all run on
  types), then, on a path that proceeds past the `.ask` defer, reads one more piece of
  metadata: the pasteboard-declared `org.nspasteboard.source` value, ORed into the deny
  check and preferred for attribution when present (fix-14) -- a live pasteboard value
  read, metadata by convention rather than clip content. Only after that does it read contents, once per real
  `changeCount` change — so a normal copy triggers at most the expected one-time
  per-app prompt. The `types()` funnel is the no-read shape-learning channel.
  `accessBehavior` is now reflected through the `pasteboardAccess` member on
  `PasteboardSnapshotting` (gated `15.4+` in `SystemPasteboardSnapshot`, `.unknown`
  below), and a `.alwaysDeny` choice short-circuits capture as the `accessDenied` skip
  before any byte read (feature-07). The async `detectPatterns`/`detectMetadata`/
  `detectValues` APIs remain deferred (feature-07b).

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

> **No native transient constant at this target.** macOS exposes no
> `NSPasteboard.PasteboardType` constant for transient content on macOS 15
> (compile-verified: `NSPasteboard.PasteboardType.transient` does not exist in the
> SDK at the `arm64-apple-macos15.0` target). The community
> `org.nspasteboard.TransientType` marker above is the only transient signal
> CopyNest honors.

```swift
let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

func shouldStore(_ pasteboard: NSPasteboard) -> Bool {
    let types = pasteboard.types ?? []
    if types.contains(concealed) { return false }
    if types.contains(transient) { return false }
    return true
}
```

When CopyNest *itself* puts sensitive data back on the pasteboard (e.g. a pinned
secret), it should also set `org.nspasteboard.ConcealedType` so other clipboard
managers don't capture it.

### Additional security rules
- **Encrypt history at rest.** Payload contents are sealed with AES-256-GCM
  (`CryptoBox`); the master key lives in the **Keychain** (this-device-only), never in
  UserDefaults/plist. The dedupe fingerprint is a keyed HMAC, not a bare hash, so the
  store can't be used to confirm guessed values. On Apple-silicon / T2 hardware the
  master key is **hardware-wrapped (feature-11):** it is ECIES-wrapped under a permanent,
  non-extractable Secure Enclave P-256 key (`.privateKeyUsage` only — silent unwrap on
  launch, NOT the Touch-ID lock, which is feature-05), and only the wrapped blob + `keyID`
  persist (`SecureEnclaveMasterKeyStore` via `MasterKeyStoreFactory`); older Intel without
  an SE uses the software `KeychainMasterKeyStore` (raw key, unchanged). The one-time
  migration preserves the `keyID` byte-for-byte, so `CryptoBox`'s AAD and every existing
  sealed row are unchanged. The permanent SE key only succeeds in the signed sandboxed
  `.app`; under `swift test`/`make run` the store falls back to software, so the SE path is
  verified manually in the signed app. **fix-20 hardened the Keychain access itself:** both
  stores now read/write through a shared `KeychainItemEngine` that prefers the
  data-protection keychain (where `ThisDeviceOnly` is actually enforced) and migrates a
  legacy-file item into it lazily (add → byte-verify read-back → delete legacy last → write
  a `<service>.dpMigrated` tombstone), so a later unsigned run that can't reach DP fails
  loud instead of minting a duplicate key over migrated history. The tombstone is consulted
  whenever DP fails to answer `.present`, not only on a DP `.error`: an empirical audit
  (ad-hoc-signed probe binary) found an unsigned process's DP presence/fetch reads return
  `errSecItemNotFound` (mapped to `.absent`), only a DP ADD returns `errSecMissingEntitlement`
  (-34018), so the `.absent` arm needed the same tombstone check as `.error` (dated correction,
  2026-07-25; the shipped mechanism at first only checked `.error`). `MasterKeyStoreFactory`
  now picks the store from COMMITTED Keychain state before consulting the SE probe, so a
  transient probe blip can never orphan SE-wrapped history; key creation is add-only with
  duplicate-refetch convergence, and `rotate()` is gone (an unconditional delete-then-add
  could destroy a key another process just committed; the planned re-key feature needs its
  own re-encrypting two-phase API). A present-but-unparseable Keychain item now throws
  `corruptItem` naming the field shape and is never treated as absent, never minted over.
  Detail: `docs/components/security-arch.md`. Full-database encryption (SQLCipher), which
  would also cover the metadata columns, is a tracked follow-up.
- **Decrypt failures surface, never leak (fix-21).** A read that fails to open stays
  fail-soft (the row lists, paste no-ops) but is no longer silent: `DecryptFailureClass
  .classify` names it `keyMismatch`/`authFailure`/`corruptPayload`. The two channels carry
  different amounts of the same metadata, by design: the log line (`appLog.error`,
  unmuteable, the audit trail) carries the class counts, up to 5 item ids, and the distinct
  mismatch `key_id`s involved; the notice (`NoticeKind.decryptFailure`, suppressible)
  carries the count alone, no ids and no `key_id`s. Neither channel ever carries plaintext,
  ciphertext, or a length. A broken row renders inline as "Can't read this item," never
  masked, never silently absent. The Secure Enclave software-fallback advisory
  (`NoticeKind.secureEnclaveFallback`) is the first notice kind that can never be muted
  (`isSuppressible == false`, a per-kind override on an otherwise-advisory kind), because a
  standing at-rest-key downgrade must stay visible. A tombstoned (already-migrated-elsewhere)
  Keychain item now throws a dedicated error instead of a synthesized OSStatus. Detail:
  `docs/components/security-arch.md`, `docs/components/storage-arch.md`.
- **Concealed-by-default mindset.** Provide a per-app/per-source ignore list and
  auto-expiry for stored items; default to conservative retention.
- **PII tagging is tag-only, never redaction (feature-08, shipped).** The classifier's
  NaturalLanguage layer (`Classifier/PIITagging.swift`: `NLTagger` person names EN-gated,
  `NSDataDetector` phone/address) tags a clip as `PrimaryType.personalInfo` so the user can
  filter it and set its category TTL. It emits rule `.tag` only: a PII row is a normal,
  previewable, pasteable row, never auto-dropped, never masked, and never promotes a row to
  `.credential` (PII labels are `isCredentialShape == false`). On-device, no permission/
  entitlement; the detection text is never logged. Names are EN-only in v1 (RU/ES/DE/FR is a
  v1.1 follow-on); email stays the format layer's. Behind the injectable `PIITagging` seam so
  the classifier stays headless-unit-testable, mirroring `ScreenRecordingDetector`.
- **Auto-clear and auto-expiry.** History can be cleared, and per-category TTLs
  are enforced: expired unpinned items are hidden at query time and purged
  (ciphertext included) on every capture and panel open. Pinning is the explicit
  "keep past TTL" override. Never retain secrets indefinitely without user intent.
- **Clipboard image capture + user notices (ui-12).** Clipboard image/screenshot capture is an
  opt-out toggle (`AppSettings.captureClipboardImages`, default on), independent of the folder-watch
  `screenshotAutoCaptureEnabled`. There is no reliable screenshot-vs-pasted-image signal, so it
  gates ALL clipboard images, and it gates BEFORE the size check in `CaptureCoordinator.handle()`
  so a disabled feature never emits a notice (it also drops any fitting text on that same clip,
  since the gate can't read the text to check it fits without giving up its no-read property). The
  capture loop stores every representation, image or not, that fits its cap and drops an oversized
  sibling on its own (a screenshot's `public.tiff` may be huge while its `public.png` fits, and
  fix-19 applies the identical policy to non-image siblings like a huge inline-data-URI
  `public.html`); it only skips+notifies when nothing at all fits, in a fixed arm order
  (`.oversizedImage` > `.unreadableImage` > `.oversizedText` > `.empty`; the never-suppressible
  failure deliberately outranks the muteable advisory). When CopyNest skips or fails a capture it
  tells the user via the in-app `NoticeCenter` (CopyNestCore, UI-free; surfaces: menu-bar badge,
  popover card, fallback-menu row, panel `NoticeBanner`). `NoticeKind` currently has seven cases,
  split by severity: advisory and suppressible (`oversizedImageSkipped`, fix-19's
  `oversizedTextSkipped`, fix-17's `settingsReset`) and permission/action-needed, never suppressible
  (`clipboardCaptureFailed`, `watchedFolderAccessLost`, and the two ui-15 access-consent kinds).
  **Invariant:** a permission/action-needed kind can never enter `AppSettings.suppressedNotices`
  (guard in `NoticeCenter.suppress`; unit-pinned, a release blocker if violated). A notice carries
  METADATA ONLY (kind, byte cap, source name, folder name), never clipboard content, and nothing is
  logged with content.
- **Plaintext never leaves the device.** Clipboard *contents* must never leave the
  device in readable form, and no telemetry may ever include clipboard content. The
  only bytes permitted to leave are zero-knowledge end-to-end-encrypted ciphertext that
  neither Apple nor the project can decrypt, and only after explicit user opt-in (the
  planned iCloud sync; see `docs/design.md` §6 to §8). The encryption key never leaves
  the device unwrapped.
- **Sandbox + least privilege.** The App Sandbox is enabled. Every entitlement is
  documented (purpose, and whether it is used today or forward-declared for the planned
  sync) in `docs/design.md` §7.5 and inline in `CopyNest.entitlements`.
- **Polling note:** `NSPasteboard` has no change notification; managers poll
  `changeCount`. Poll on a timer, run the **detect** APIs and the sensitivity
  check **first** (see §5 — avoids the macOS 15.4+/Tahoe access prompt), and only
  then read contents.
- **Set `org.nspasteboard.source`** to the originating app when re-placing data,
  per the nspasteboard.org convention. CopyNest also honors it on capture (fix-14):
  the declared value, when present, is OR'd into the deny-list check and preferred
  over the frontmost-sampled app for attribution.
- **Screen-capture protection (and its debug-only opt-in).** The history panel and
  any window holding clipboard contents are excluded from screen capture
  (`NSWindow.sharingType = .none`, see `docs/design.md` §6.5). A single
  off-by-default opt-in (`ScreenCapturePolicy` in `CopyNestCore`) can flip protected
  windows to `.readOnly` so UI automation can screenshot them — but **only under
  `#if DEBUG`**; in release the protection is hard-wired on. Used by the
  `copynest-ui-automation` skill. New capture-protected windows must route through
  `ScreenCaptureExclusion` (`CopyNestUI`, which reads `ScreenCapturePolicy`), never
  hard-code `.none`.
- **No debug-only capability may reach a release build.** Any developer/diagnostic
  escape hatch that weakens a security guarantee (capture bypass, plaintext dumps,
  disabled markers, test-only stores) must be gated behind `#if DEBUG` *and*
  off by default, with no release code path that can enable it. Treat a
  debug-weakening that isn't `#if DEBUG`-gated as a release blocker.

### Reference implementations to learn from
- **Maccy** (open source, GPL) — a good, well-respected model for pasteboard
  polling and sensitivity handling: <https://github.com/p0deje/Maccy>.

---

## 7. Build & development workflow (actual)

The Swift Package builds and tests directly:

```bash
swift build          # builds CopyNestCore, CopyNestUI, and the CopyNestApp executable
swift test           # runs the suite (classifier, Luhn, crypto, capture)
```

Convenience targets in the `Makefile`:

```bash
make build           # swift build
make test            # swift test
make run             # swift run CopyNestApp (unbundled smoke run, no sandbox)
make project         # xcodegen generate -> CopyNest.xcodeproj
make open            # generate the project and open it in Xcode
```

For a signable, archivable `.app` (sandbox + entitlements), generate the Xcode
project from `project.yml` (`make project`, needs `brew install xcodegen`) and use the
**CopyNest** scheme; set `DEVELOPMENT_TEAM` in `project.yml` first.
`xcodebuild -scheme CopyNest test` then works against the generated project.

**Code style:**
- Follow standard Swift API Design Guidelines and idiomatic SwiftUI/AppKit.
- If `swiftformat`/`swiftlint` configs are added, run them before committing and
  document the commands here.
- Match the style of surrounding code once code exists.

**Comments — minimal, and only where they earn their place:**
- Don't narrate what the code already says. A comment that restates the next line
  is noise; delete it. Names and types should carry the *what*.
- Keep a comment when it explains *why*: a non-obvious decision, a security
  invariant, a workaround for an OS/API quirk, a subtle concurrency constraint, or
  a "looks wrong but is deliberate" choice. Those are the comments that save the
  next reader.
- Prefer one tight sentence over a paragraph. If a block needs a long explanation
  to be understood, that's usually a sign to simplify the code, not to add prose.
- After writing or changing code, run the **`/simplify`** skill over the diff to
  strip redundant comments and tighten the rest. Use it as the default cleanup
  pass before committing.

**Writing style (comments, commits, docs, PRs) — humanize:**
- Write like an engineer talking to a colleague, not like marketing or generated
  documentation. Plain, direct, specific.
- No em dashes (`—`) in prose; use a comma, parentheses, or split the sentence.
- Avoid the AI-tell vocabulary and patterns: `delve`, `leverage` (verb),
  `seamless(ly)`, `robust` (outside code), `comprehensive`, `crucial`, `pivotal`,
  `underscore`, `bolster`, `realm`, `landscape`/`tapestry` (metaphorical), snappy
  triads ("fast, safe, and simple"), "it's not just X, it's Y", and filler openers
  like "It's worth noting that…". State the point.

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
- **Consult the design docs.** Two documents in `docs/` hold the design intent:
  [`docs/design.md`](docs/design.md) covers architecture, security, storage, sync,
  and platform targeting; [`docs/ui-design.md`](docs/ui-design.md) is the UI spec
  (screen inventory, interaction / smart-paste model, ASCII mockups, and a
  per-surface shipped/planned status). Read the relevant one before changing
  behaviour or UI, and update it when the code diverges.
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

## graphify

This project has a knowledge graph at graphify-out/ with god nodes, community structure, and cross-file relationships.

Rules:
- For codebase questions, first run `graphify query "<question>"` when graphify-out/graph.json exists. Use `graphify path "<A>" "<B>"` for relationships and `graphify explain "<concept>"` for focused concepts. These return a scoped subgraph, usually much smaller than GRAPH_REPORT.md or raw grep output.
- If graphify-out/wiki/index.md exists, use it for broad navigation instead of raw source browsing.
- Read graphify-out/GRAPH_REPORT.md only for broad architecture review or when query/path/explain do not surface enough context.
- After modifying code, run `graphify update .` to keep the graph current (AST-only, no API cost).
