# Clipboard Manager for macOS: Conceptual Design & Technical Stack (v4)

**A privacy-first clipboard history manager for macOS Sequoia (15) and Tahoe (26+), with iCloud sync to iPhone and iPad.**

> Status: Conceptual design (no code). Revision 4. Primary hotkey **⌥⌘V**, default capacity **25** (Win 11 parity, configurable up to 5000), per-image cap **10 MB**.
>
> **Reconciliation note.** v4 resolves earlier choices as follows:
> - *Platform scope:* **Mac + iOS companion (iPhone/iPad)**. Aligns with the iCloud E2EE sync requirement in v4.
> - *Distribution:* **Mac App Store only** (confirmed). Auto-paste ships via the Accessibility runtime permission, which is not an entitlement and not gated by review. Reviewers may still question the feature; see §7.5 **Review-risk contingency** for the documented fallback if auto-paste is rejected.
> - *Auto-paste default:* **On by default.** First-launch onboarding requests both the pasteboard "always allow" prompt and the Accessibility permission. If the user declines Accessibility, the app falls back to single-clipboard-write semantics (the user presses ⌘V themselves) and surfaces a "Enable one-key paste" hint in Settings.

---

## 0. macOS Version Targeting

| macOS | Code name | Released | Pasteboard privacy alert? |
|---|---|---|---|
| 15.0 – 15.3 | Sequoia | Sept 2024 | No alert (legacy behavior) |
| 15.4 – 15.x | Sequoia | Mar 2025+ | **Developer preview only**, opt-in via `defaults write <bundle> EnablePasteboardPrivacyDeveloperPreview -bool yes`. Not shown to end users by default. |
| **26.x** | **Tahoe** | Sept 2025 | **Enforced for end users.** Detect APIs and `accessBehavior` are the supported path. Last release supporting Intel Macs. |
| 27.x | (TBD) | Sept 2026 | Apple silicon only. Expect continued tightening. |

> Apple skipped numbering 16–25 to align macOS naming with iOS year-based versions (iOS 26, macOS 26, etc.). There is no macOS 16, 17, 18, 19, 20, 21, 22, 23, 24, or 25.

**Implication:** the app must run cleanly on Sequoia without triggering the dev-preview alert, and must use the new detect/`accessBehavior` APIs on Tahoe and forward. The minimum deployment target is macOS 15 (see `Package.swift`); the build uses whichever SDK the host Xcode provides, and forks the capture path with `if #available(macOS 26.0, *)`.

---

## 1. Executive Summary

A native macOS menu-bar app that delivers Windows 11's clipboard-history experience on Apple's platform, with strong encryption, automatic credential redaction, screen-capture protection, and end-to-end-encrypted iCloud sync to iPhone and iPad.

The product is shaped by three immovable facts:

1. **Windows 11 sets the feature floor.** ⊞-V opens history, items pin, paste-as-plain-text works, sync follows the user across devices. The app must match every one of those features without compromise.
2. **macOS 26 ships its own clipboard history in Spotlight** (30 min / 8 h / 7 d retention, no pinning, plaintext on disk, has leaked through screen recording). The differentiator is therefore **security**, not the existence of history itself.
3. **macOS 26 introduced an iOS-style pasteboard privacy alert.** Apps that read `NSPasteboard.general` outside a user-initiated paste action can be required to re-prompt. The app is designed around the new `accessBehavior` API and the new non-reading **detect** APIs from day one, asks for "always allow" exactly once during onboarding, and never polls more than necessary.

**The headline experience.** Press **⌥⌘V** anywhere → the panel appears with searchable history, image previews, source-app attribution, and per-item lifetimes → press Return on any entry and it (a) becomes the active system clipboard so a follow-up ⌘V works, and (b) is auto-pasted into the focused field. Sensitive items (API keys, passwords, JWTs, credit cards) are detected and either dropped or stored with a 60-second TTL behind Touch ID. Everything is encrypted at rest with a key sealed in the Secure Enclave. The panel is invisible to screen recorders. History syncs end-to-end-encrypted to your other Apple devices through your own iCloud account.

---

## 2. Research Recap

### 2.1 Windows 11 Clipboard History: Full Feature Inventory

| # | Feature | Windows 11 behavior |
|---|---|---|
| 1 | Activation | Off by default; ⊞-V → "Turn on" |
| 2 | Hotkey to open panel | **⊞-V** |
| 3 | Capacity | 25 entries rolling, oldest unpinned evicted |
| 4 | Per-item size cap | 4 MB |
| 5 | Persistence | Cleared on reboot **except pinned items** |
| 6 | Supported types | Text, HTML, bitmap |
| 7 | Pin / favorite | Yes |
| 8 | Paste-as-plain-text | Yes |
| 9 | Image preview | Yes (from supported apps only) |
| 10 | Cloud sync | Optional, tied to Microsoft account |
| 11 | Clear all (preserves pinned) | Yes |
| 12 | Per-item delete | Yes |
| 13 | Search | **No** — known gap |
| 14 | Resize | **No** — fixed-size panel |
| 15 | Encryption at rest | **No** |
| 16 | Credential detection | **No** |
| 17 | Per-item TTL | **No** |
| 18 | Source-app attribution | **No** |
| 19 | Screen-record protection | **No** |

Items 13–19 are the gaps this design closes.

### 2.2 macOS 26 Tahoe: Built-in Spotlight Clipboard

- Toggle: System Settings → Spotlight → "Results from Clipboard"
- Hotkey: ⌘-Space then ⌘-4
- Retention: 30 min / 8 h / 7 d (added in 26.1; original Tahoe was 8 h fixed)
- No pinning, no editing, no per-item TTL, no credential redaction, no source attribution, no encryption at rest. Items have appeared *unredacted* during screen recording in early Tahoe builds.
- Does not sync. Universal Clipboard / Handoff is a separate one-item-at-a-time mechanism.
- Apple's own clipboard manager is exempt from the privacy alert it imposes on third parties.

### 2.3 The macOS 26 Pasteboard Privacy Model

- **`NSPasteboard.accessBehavior`** (read-only): `alwaysAllow` / `neverAllow` / `askEveryTime`. Reflects the user's choice for our app.
- **Detect APIs** examine the *types/UTIs* on the pasteboard without reading bytes — **does not** trigger the alert.
- **Reading bytes** outside a user-recognized paste gesture **may** trigger the alert if `accessBehavior` ≠ `alwaysAllow`.
- Reset via `tccutil reset Pasteboard <bundle-id>`.
- Apple has not (as of writing) finalized the public Info.plist key for the usage string. Treat as emerging API.

### 2.4 Standardized Sensitive-Content Markers

| Marker UTI | Meaning | Action |
|---|---|---|
| `org.nspasteboard.ConcealedType` | Confidential (passwords) | **Never store**; visually mask if briefly shown |
| `org.nspasteboard.TransientType` | Will be replaced shortly | **Never store** |
| `org.nspasteboard.AutoGeneratedType` | Programmatic, not a user copy | **Never store** |
| `org.nspasteboard.source` | Originating app bundle id | Attribute and display |

---

## 3. Platform Constraints That Shape the Design

| Constraint | Implication |
|---|---|
| Pasteboard privacy alert (macOS 26+) | Use `accessBehavior` + detect APIs. Onboarding requests "always allow" once with a clear justification string. |
| `NSPasteboard` has no change-notification API | Poll `changeCount`. Adaptive interval (1 Hz idle, 4 Hz briefly after focus change). Detect-types-first to avoid reading bytes when not needed. |
| AppKit only works in a GUI login context | Capture lives in a per-user **LaunchAgent** registered via `SMAppService` (macOS 13+), not a system daemon. |
| **⌥⌘V conflicts with Finder's "Move Here"** (after a ⌘C, ⌥⌘V moves instead of copying) | A globally-registered hotkey takes priority — pressing ⌥⌘V opens the panel even in Finder. Side effect: Finder's "Move Here" via keyboard is shadowed; users can still drag with the option key, or add Finder to the per-app exclusion list to pass ⌥⌘V through. |
| ⌥⌘V also has bindings in some IDEs (Xcode "Show Quick Help", VS Code paste-related actions in some configs) | These IDEs allow rebinding; document this in onboarding. |
| Sandbox + notarization for distribution | App Sandbox + Hardened Runtime; entitlements for Keychain access groups, Apple Events (auto-paste), and (optionally) Accessibility. |
| Universal Clipboard (Handoff) | Items arrive as if copied locally. We capture them and mark source as `Handoff`, honoring any markers present. |
| iOS clipboard capture is more restricted | The iOS companion can **read** the pasteboard only while foreground active. The model is "Mac is the writer, iPhone/iPad are readers + selective writers." See §8.3. |
| macOS 26 Spotlight Clipboard is exempt from the alert | We can't replicate that. The pitch is "stronger features, with one permission cost." |
| Screen-recording leak (Tahoe initial) | Our windows opt out of screen capture (§6.5). |
| First-party apps don't always use markers | Classifier (regex + entropy + NaturalLanguage) compensates; conservative-by-default. |
| Tahoe is the last Intel-supporting macOS | Apple silicon is primary. Use Secure Enclave where available; software-protected key on Intel as fallback. |

---

## 4. Product Concept

### 4.1 Vision

> A secure, native, keyboard-first clipboard companion for macOS 15 and macOS 26+ that captures everything you copy, treats every entry as potentially sensitive, gives precise control over what is kept and for how long, and syncs end-to-end-encrypted to your iPhone and iPad.

### 4.2 Differentiation Matrix

| Feature | Win 11 | macOS 26 Spotlight | **This app** |
|---|---|---|---|
| **Open panel** | ⊞V | ⌘-Space → ⌘4 | **⌥⌘V** (default; user-rebindable) |
| Capacity | 25 | "10+", undocumented | **25 default** (Win 11 parity); configurable up to **5000** |
| Per-item text size | 4 MB | Undocumented | 4 MB inline + larger via overflow store |
| **Per-item image size** | 4 MB | Undocumented | **10 MB** (larger images skipped with brief notification) |
| Retention | Until reboot, pinned forever | 30 min / 8 h / 7 d | **Per-category TTL** + global default; pinned never expire |
| Pin / favorite | Yes | No | Yes, with optional per-pin Touch ID |
| Search inside panel | No | Yes | Yes. FTS5 over decrypted content (in memory) |
| Image preview | Yes | Yes | Yes, with EXIF stripped and a thumbnail-only mode |
| Paste as plain text | Yes | No | Yes (⌥Return on a row, or "Paste as text" action) |
| Clear all (keep pinned) | Yes | Yes | Yes |
| Per-item delete | Yes | Yes | Yes |
| Cloud sync | MS account | No | **iCloud, end-to-end encrypted** |
| Cross-device | Win ↔ Win | No | **Mac ↔ Mac ↔ iPhone ↔ iPad** |
| Encryption at rest | No | No | Yes. **AES-256-GCM, key in Secure Enclave** |
| Credential auto-detection | No | No | Yes. Markers + regex + entropy + NL |
| Per-item TTL | No | No | Yes, with countdown UI |
| Screen-record protection | No | No (leaks) | Yes. `sharingType = .none` plus active-recording masking |
| Source-app attribution | No | No | Yes. Icon and name per item |
| Biometric reveal | No | No | Yes. Touch ID / Optic ID |
| Smart-paste replacing system clipboard | Yes | Yes | Yes (described §4.5) |
| Multi-clip "compose paste" | No | No | Yes (V1.1) |
| Format-stripping | Plain text only | No | Plain text, Markdown round-trip, code-block detect |

### 4.3 Personas

1. **Engineer / power user.** Snippets, paths, tokens, IDs all day. Wants search, pinning, paste-as-plain-text, source attribution.
2. **Privacy-conscious knowledge worker.** Confidential drafts. Wants TTL, redaction, encryption, screen-record safety.
3. **Multi-device Apple user.** Copies on Mac, pastes on iPhone or iPad and back. Wants iCloud sync without a third-party server.

### 4.4 Core User Stories (MVP)

1. As a user I press **⌥⌘V** and see my history newest-first.
2. As a user I can search history by content and by source app.
3. As a user I select an item and (by default) it is auto-pasted into the focused field via a synthesized ⌘V; the system clipboard is also updated so a subsequent manual ⌘V pastes the same item (§4.5). If I declined the Accessibility permission, the clipboard is updated but I press ⌘V myself.
4. As a user I can paste an item as plain text via ⌥Return on a row, or by selecting "Paste as text" from the row's action menu.
5. As a user I can pin an item; pinned items survive clears, reboots, and TTLs.
6. As a user I can set a global TTL and per-category overrides ("credentials 60 s, links 30 d, everything else 7 d").
7. As a user, copies originating from my password manager never appear in history.
8. As a user I can require Touch ID before the panel reveals contents and to reveal masked credential rows.
9. As a user I can lock the app immediately (**⌃⌥⌘L**), wiping in-memory plaintext and forcing re-auth.
10. As a user the app's panel cannot leak via screen recording or screenshots.
11. As a user I get exactly one OS-level prompt (the pasteboard "always allow"). After that the app never bothers me again.
12. As a user my Mac history syncs encrypted to my iPhone and iPad; nothing the vendor or Apple can read leaves my device.
13. As a user I can clear iCloud history from any device and have all devices reflect it within seconds.
14. As a user the default 25-item history can be expanded if I need more — there is a slider in Settings up to 5000.

### 4.5 Smart-Paste Semantics

When the user invokes ⌥⌘V and chooses an entry:

1. The app writes that entry's payload back to `NSPasteboard.general`. A **subsequent ⌘V will paste the same item**, matching Windows 11 behavior.
2. **Auto-paste (Settings toggle, on by default)**: the app **synthesizes a ⌘V keystroke** into the previously focused application via `CGEventPost`, so the paste happens automatically without the user pressing ⌘V again. Requires the **Accessibility runtime permission** (gated by `AXIsProcessTrusted()`; not a sandbox entitlement). Onboarding requests it on first launch. If not granted, step 1 still happens and the user presses ⌘V manually; the app surfaces a non-blocking "Enable one-key paste" hint in the panel footer and in Settings → General.
3. The "previous active clipboard item" is **preserved as the new top-of-history entry**, so the user never loses anything; it becomes the first row in ⌥⌘V again.
4. **Format preservation**: when the row is selected with Return, all original UTIs are restored to the pasteboard (RTF, HTML, plain text, image). With ⌥Return, only `public.utf8-plain-text` is written.
5. **Originating-app focus**: the panel records the previously active app when ⌥⌘V is pressed and restores focus to it before posting the synthesized ⌘V. Without this, the synthesized ⌘V would land in the panel itself.

---

## 5. Information Architecture & Data Model

### 5.1 Entities

```
ClipItem
  id: UUID
  contentRefs: [ContentRef]    // multi-UTI: text, RTF, HTML, image, file URL
  primaryType: enum { text, link, image, file, color, code, credential, other }
  sourceBundleID: String?
  sourceAppName: String?
  sourceDevice: enum { thisMac, otherMac, iPhone, iPad, Handoff }
  capturedAt: Date
  expiresAt: Date?              // computed from category + global rules
  pinned: Bool
  redacted: Bool                // true => stored as masked metadata only
  byteSize: Int
  contentHash: SHA-256          // dedupe + change detection
  classifierLabels: [Label]     // {ApiKey, JWT, CreditCard, Email, ...}
  encryption: { keyId, nonce, tag }
  cloudSyncState: enum { local, syncing, synced, conflict }
```

### 5.2 Capacity & Size Defaults

| Setting | Default | Range / behavior |
|---|---|---|
| Max items in history | **25** | Slider in Settings, 25 → 5000. Pinned items don't count toward the cap. |
| Max image size per item | **10 MB** | Larger images are skipped with a one-line user notification ("Image > 10 MB not captured"). |
| Max text size per item inline | 4 MB | Larger text payloads are stored in the encrypted overflow blob store rather than inline. |
| Max file-reference size | unlimited (we only store the URL/path bookmark, not the file content) | The referenced file is opened lazily on paste. |
| Eviction policy | **LRU on capturedAt for unpinned** when the cap is reached | Pinned items are immune to LRU eviction; only TTL or explicit delete removes them. |

This mirrors Windows 11's capacity defaults exactly while giving the user a generous escape hatch through configuration.

### 5.3 Storage Layout

- **Primary DB**: SQLite via [GRDB.swift](https://github.com/groue/GRDB.swift) with **SQLCipher** for whole-database AES-256 encryption.
- **Location**: `~/Library/Group Containers/<TeamID>.<bundle>/db/clipboard.sqlite` — excluded from Time Machine and iCloud Drive via xattr.
- **Large blobs (images > 256 KB, files)**: separate AES-256-GCM-encrypted blob files in the same Group Container, key-wrapped by the master key.
- **Master key**: 256-bit symmetric, generated on first launch, stored in the **login keychain** with `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, and on Apple silicon **wrapped by a Secure Enclave-resident** EC key.
- **Search index**: SQLite **FTS5** virtual table over decrypted content, **rebuilt in memory** on unlock, never persisted in plaintext.
- **In-memory representation**: bounded LRU; plaintext purged on lock, on idle timeout, or on the panic hotkey.

### 5.4 Capture Pipeline

```
LaunchAgent timer  (1 Hz default, adaptive)
        │
        ▼
NSPasteboard.changeCount changed?  ── no ──► sleep
        │ yes
        ▼
detect(types:)  ──► known sensitive marker?
   │                    │
   │ ConcealedType  ────┼──► drop, log "skipped: concealed", no byte read
   │ TransientType  ────┤
   │ AutoGeneratedType ─┘
   │
   ▼
read NSPasteboardItem(s)  (one access, all needed UTIs at once)
        │
        ▼
Size check  ─► image > 10 MB? ─► skip + notify user briefly
        │
        ▼
Classifier  ─► sensitive shape detected? ─► apply RedactionRule
        │                                   (drop / store-masked / short-TTL)
        ▼
Hasher  ─► duplicate of most recent? ─► update lastSeenAt only
        │
        ▼
Encrypt(payload, masterKey)  ─► persist ClipItem
        │
        ▼
Cap enforcement  ─► count > maxItems(unpinned)? ─► evict LRU unpinned
        │
        ▼
XPC notify UI  +  CloudKit queue (if sync enabled)
```

Two design points:

- The `detect` step happens **before** any byte read. On macOS 26+, asking for types is free (no privacy alert); reading bytes is the gated action. Marker-tagged items are filtered without ever reading their content.
- **Adaptive polling**: 1 Hz at idle, 4 Hz briefly after focused-app change (`NSWorkspace.didActivateApplicationNotification`), back to 1 Hz after 5 s of no copy activity. CPU and battery cost is negligible; perceived latency stays under 250 ms.

---

## 6. Security Architecture

### 6.1 Threat Model

| Adversary | In scope? | Mitigation |
|---|---|---|
| Brief unsupervised access to unlocked Mac | Yes | Idle auto-lock, optional Touch ID reveal, panic hotkey ⌃⌥⌘L |
| Forensic recovery of disk after theft (FileVault on) | Yes | DB encrypted independently of FileVault; key bound to login keychain; Secure Enclave wrap on Apple silicon |
| Malware running with same UID | Partial | Sandbox + Keychain ACLs limit reach. Honest limitation: a same-UID keylogger sees what we capture too. |
| Network adversary (sync mode) | Yes | E2EE: passphrase-derived key (Argon2id) wraps record key; CloudKit only sees ciphertext |
| Apple, the project itself, any vendor | Yes (zero-knowledge) | No telemetry by default; keys never leave device unwrapped; CloudKit ciphertext is opaque |
| Co-resident apps reading the pasteboard | Out of scope | OS-level alert handles this; the app does not duplicate that work |
| **Screen capture / screen recording / screen sharing** | Yes | **Layered defense, see §6.5** |
| Lost iPhone / iPad with synced history | Yes | E2EE. Wiping the app on a lost device plus key rotation removes access |

### 6.2 Cryptography

- **Items at rest**: AES-256-GCM, unique 96-bit nonce per item, AAD = item id + UTI list.
- **DB file**: SQLCipher (AES-256, PBKDF2-HMAC-SHA512), key from Keychain.
- **iCloud sync**: client-side wrap with key derived from user's sync passphrase via **Argon2id** (memory ≥ 64 MB, t ≥ 3, p = 1). CloudKit private DB stores only opaque ciphertext + metadata (timestamp, item id, size). The user's iCloud Keychain is *not* used to store the sync passphrase — the passphrase exists only in user memory + (optionally) the local Keychain on each device, gated by Touch ID.
- **Key rotation**: master key rotation lazily re-encrypts items in a background queue. Sync passphrase rotation re-encrypts the wrapping layer and pushes new ciphertext to CloudKit.
- **Secure deletion**: deleting an item destroys its key wrap entry — the on-disk ciphertext becomes unrecoverable. Periodic `VACUUM` after bulk deletes.

### 6.3 Sensitive-Content Detection (layered, all on-device)

1. **Marker layer (cheapest, runs on detect-types result)**: nspasteboard.org markers → never store.
2. **Source layer**: bundle-id allowlist of known credential-stamping apps (1Password, Bitwarden, Dashlane, KeePassXC, Apple Passwords) → treat as credential category even without markers.
3. **Format layer (regex)**: API keys, JWTs, AWS keys (AKIA…), GCP service account JSON, SSH private blocks, credit cards (Luhn-validated), IBAN, US SSN, GitHub PATs (`ghp_…`), Slack tokens (`xox[baprs]-…`), `.env` lines, `Authorization: Bearer …`.
4. **Entropy layer**: Shannon entropy ≥ **4.0 bits/char** on tokens of length ≥ 20 and no whitespace → classify as **high-entropy secret**. Tuned to fire on random tokens (`A8f...`) and not on natural-language prose. Skipped when the format layer already labeled the item.
5. **Natural-language layer**: Apple's **NaturalLanguage** framework (`NLTagger` + `NLLanguageRecognizer`) detects person names, postal addresses, and phone numbers; these are **not** auto-redacted but are tagged so the user can filter or set category-specific TTLs. Locale-aware (EN/RU/ES/DE/FR for v1).

> Each layer's outcome maps to a **RedactionRule**: `Drop` (never store), `StoreMasked` (metadata only — kind, length, source app — content discarded), `ShortTTL` (store encrypted with TTL = 60 s, masked in list, Touch ID to reveal), or `Tag` (store normally, attach a label for filtering). Defaults: marker → `Drop`. source → `ShortTTL`. format → `ShortTTL` for credentials, `Tag` for PII. entropy → `ShortTTL`. NL → `Tag`. All defaults are user-overridable per category in Settings → Security.

### 6.4 Auth, Lock, and In-Memory Hygiene

- **Idle auto-lock**: configurable timeout (default 5 min) wipes the in-memory plaintext LRU and the in-memory FTS5 index; re-opening the panel requires Touch ID / Optic ID (if enabled) or simply re-decrypting from the on-disk DB (key still in Keychain).
- **Panic hotkey** (default ⌃⌥⌘L): immediately wipes in-memory state, re-locks Touch-ID-gated reveals, and dismisses the panel.
- **Re-key on demand**: Settings → Security → "Rotate encryption key" generates a new master key, lazily re-encrypts items in the background, and zeroes the prior key.
- **No plaintext logging, ever.** OSLog messages carry only item IDs, sizes, and category labels — never content. Crash reports go through Apple's first-party reporter (opt-in) and contain no payload data.

### 6.5 Screen-Capture / Screen-Recording Protection

Layered, because the OS provides multiple knobs and none alone is sufficient:

1. **`NSWindow.sharingType = .none`** on the panel window and any preview windows. This excludes them from screencaps, screencast frames, AirPlay, and screen sharing.
2. **Active recording detection**: subscribe to `CGDisplayStream` lifecycle / `SCStream` start notifications and switch the UI into **masked mode** (rows show only category + length + source app icon; preview pane shows "Hidden while recording"). User must explicitly re-reveal per item with Touch ID.
3. **`textInputContext.allowedInputSources` audit** on the preview text view, so input methods that ship a screenshot-based UI cannot snapshot the content.
4. **Drag-out guard**: dragging a Sensitive row out of the panel requires Touch ID; the drag image is replaced with a generic redacted placeholder.

These four together close the leak path that has been observed in early Tahoe Spotlight Clipboard.

---

## 7. Technical Stack

### 7.1 Language & Frameworks

- **Swift 6** with strict concurrency (`@MainActor`, actors, structured concurrency).
- **SwiftUI** for the panel, preferences, onboarding. **AppKit** bridges for what SwiftUI doesn't cover: `NSStatusItem`, custom borderless floating `NSPanel`, `NSWindow.sharingType`.
- **Combine + async/await** for the capture pipeline.
- **CryptoKit** for AES-GCM, HKDF, P-256 key wrap. **swift-argon2** (vetted) for the iCloud-sync KDF.
- **Security framework** for Keychain + Secure Enclave (`SecKeyCreateRandomKey` with `kSecAttrTokenIDSecureEnclave`).
- **Vision** for OCR over image clips (so image content is searchable in FTS5).
- **NaturalLanguage** for the NL classifier layer.
- **ScreenCaptureKit / CoreGraphics** for active-recording detection.

### 7.2 Storage

- **SQLite via [GRDB.swift](https://github.com/groue/GRDB.swift)** built with **SQLCipher** (`SQLITE_HAS_CODEC=1`).
- **FTS5** virtual table over decrypted text + OCR'd text + source app name + tags. Rebuilt in memory on unlock; never persisted in plaintext.
- Schema sketch: `items(id, captured_at, expires_at, primary_type, source_bundle_id, sensitive_flag, pinned, ttl_seconds, content_hash, byte_size)`, `payloads(item_id, uti, blob_path_or_inline, nonce, tag)`, `labels(item_id, label)`, `items_fts (USING fts5)`.

### 7.3 Sync

- **CloudKit private database**, per-user. Push via `CKSubscription`.
- App-side **E2EE wrap** of the record payload before upload (§6.2). CloudKit sees ciphertext + minimal metadata only.
- **Device pairing**: device 1 generates the sync passphrase; device 2 enters it (or pairs via a short PIN displayed by device 1 + a CKShare-mediated handshake that transports the wrapped key).
- **Conflict resolution**: last-write-wins on payload (clobbering is fine — both copies were the same paste anyway); union on tags + pin flag.
- **Selective sync**: per-category toggles (e.g., "don't sync credentials"); per-device "receive-only" mode for iOS.

### 7.4 Hotkeys & Global Capture

- Carbon `RegisterEventHotKey` wrapped via [`KeyboardShortcuts`](https://github.com/sindresorhus/KeyboardShortcuts) Swift package — sandbox-friendly, well-maintained.
- Background lifecycle via `SMAppService` LaunchAgent (`LSUIElement = YES`). No `launchctl` plist hand-rolling.

### 7.5 Build, Packaging, Distribution

- **Xcode 17+**, Swift Package Manager.
- **Universal binary** (Apple silicon primary, Intel for Tahoe-compatible coverage); separate SE-wrap codepath on Apple silicon.
- **Hardened Runtime + App Sandbox** entitlements:
  - `com.apple.security.app-sandbox`
  - `com.apple.security.network.client` (CloudKit)
  - `com.apple.developer.icloud-services = ["CloudKit"]`
  - `com.apple.developer.icloud-container-identifiers`
  - `com.apple.security.application-groups`
  - `keychain-access-groups`
  - **No** `com.apple.security.automation.apple-events` entitlement is required for auto-paste: ⌘V synthesis uses `CGEventPost`, which is gated by the **Accessibility runtime permission**, not Apple Events. (Keep the door open to request it later only if a specific app needs scripted paste rather than synthesized keystrokes.)
- `Info.plist`: `LSUIElement = YES`, `NSPasteboardUsageDescription` (key name TBD when Apple finalizes it for macOS 26 — fallback to a generic string until then). No `NSAppleEventsUsageDescription` needed for v1.
- **App Store Connect submission**: include reviewer notes explaining (a) why pasteboard "always allow" is requested, (b) why Accessibility is requested (synthesized ⌘V for one-key paste), with a 30-second demo video. Frame the app as a productivity utility, not a credential-handling tool, to reduce reviewer friction.
- **Distribution**: **Mac App Store only.** Updates via the App Store. No Sparkle. No separate signing/notarization pipeline.
- **Review-risk contingency.** Accessibility is a runtime permission, not an entitlement, so review cannot block it the way it blocks `com.apple.security.temporary-exception.*`. The realistic failure modes are: (i) reviewer asks for the auto-paste *feature* to be removed. Fallback: ship with the auto-paste toggle defaulted **off** and surface it as an advanced option (single-line code change, no architectural impact). (ii) Reviewer asks for a different usage string or onboarding copy. That is a text change. The capture core, encryption, sync, and panel UX are independent of auto-paste and unaffected by either outcome.
- **Notarization** is handled by App Store ingestion; no `notarytool` step in CI. CI runs on macOS 26 runners against the App Store distribution profile.

### 7.6 Testing

- **XCTest + Swift Testing** for unit + integration.
- **ViewInspector** for SwiftUI views.
- **Pasteboard fixture harness**: drives `NSPasteboard.general` with curated payloads (every marker UTI; concealed/transient/auto-generated combinations; oversized images; credential lookalikes) to verify classifier + redaction outcomes.
- **Crypto**: KAT vectors for AES-GCM, HKDF, Argon2id; round-trip tests for SQLCipher encrypted DB and CloudKit ciphertext blobs.
- **Lock/wipe tests**: assert that after a panic-clear, in-memory plaintext is unreachable (proven via stress-injection of canary strings and a `vmmap`-style check in test).

### 7.7 Observability

- **No telemetry by default.**
- Local rotating OSLog logs scrubbed of payload content (IDs + sizes only).
- Crash reporting: Apple's first-party reporter only, opt-in, no payload symbolication.

---

## 8. Sync, Continuity, and the iOS Companion

### 8.1 Sync Surface

- **Mac ↔ Mac**: full read/write; full feature parity.
- **Mac → iPhone/iPad**: full read; selective write (see §8.3).
- **iPhone/iPad ↔ iPhone/iPad**: read/write via CloudKit; same E2EE wrap.

### 8.2 Universal Clipboard (Handoff) Interop

Handoff items appear on `NSPasteboard.general` as if locally copied. We mark `sourceDevice = .Handoff` and otherwise treat them normally. nspasteboard.org markers are honored regardless of origin.

### 8.3 iOS Companion

- iOS's clipboard-access model is **stricter than macOS 26's**: third-party apps can read `UIPasteboard.general` only while in the foreground, and Apple shows a system banner for non-user-initiated reads.
- v1 iOS app is therefore **read-mostly**: it displays the synced history, lets the user *write* a selected item to the system pasteboard (one user-initiated action per paste), and exposes a Share-sheet extension and a keyboard extension for fast paste.
- iOS app uses the same CloudKit container + E2EE wrap.
- iOS-specific UX: a custom keyboard for paste-from-history (still requires "Allow Full Access" — disclosed clearly), and an Action extension for "Send to clipboard history" from any app.

---

## 9. Distribution & Lifecycle

- **Channel**: **Mac App Store only** (see §7.5). No Developer ID channel in v1.
- **Auto-update**: App Store auto-update only. No Sparkle.
- **Versioning**: SemVer. v1 covers MVP from §4.4 + §6 minus multi-clip compose (V1.1) and snippet variables (V1.2).
- **Localization**: EN-only at launch; EN/RU/ES/DE/FR for v1.1 (matches the NL classifier coverage).

---

## 10. Recommended v1 Build Order

1. Capture pipeline + detect-API plumbing + classifier (§5.4, §6.3).
2. Storage: GRDB + SQLCipher + Keychain master key + SE wrap on Apple silicon (§5.3, §6.2).
3. Menu bar UI + **⌥⌘V** panel with search, pin, delete, preview (§4).
4. Smart-paste (§4.5) — first the clipboard-write half (works without any extra permission), then layer in Accessibility-driven auto-paste behind a feature flag so it can be defaulted off if review demands.
5. Security hardening: TTL engine, deny-list, Touch ID gate, panic hotkey, screen-record protections (§6.4, §6.5).
6. Onboarding: macOS 26 pasteboard "always allow" prompt, then the Accessibility prompt (presented as "Enable one-key paste — recommended"). Designed so declining Accessibility still leaves a fully functional app; the second prompt has a clearly labeled "Skip for now" path that does not feel like a dead end.
7. Preferences window.
8. Opt-in CloudKit E2EE sync (Mac ↔ Mac first; iOS companion ships after).
9. iOS companion (§8.3).
10. Localization + accessibility audit.

---

## 11. Open Questions

**Resolved in v4:**
- ~~Distribution channel~~ → **Mac App Store only** (§7.5).
- ~~Auto-paste default~~ → **On by default**; falls back gracefully if Accessibility is declined (§4.5).

**Still open:**
1. **Pricing/business model** — free / one-time / subscription? Affects whether Sync is gated behind a "Pro" tier. MAS-only constrains this to App Store IAP (no Stripe, no Paddle).
2. **Snippet variables** in V1.x — `{{date}}`, `{{clipboard}}`, regex transforms (Alfred / aText feature set)?
3. **OCR languages** in v1 — start with system default + EN, or include EN/RU/ES/DE/FR from launch?
4. **Pasteboard usage-description Info.plist key** — Apple hasn't published the final key as of writing; track WWDC 26 docs to lock this in before submission.
5. **App Store reviewer-notes draft** — needs to be written and rehearsed before first submission; should accompany the submission as a video walkthrough showing exactly when each permission prompt fires.

---

## 11b. UI Mockups (ASCII)

> All mockups are not-to-scale ASCII sketches. Final visual design (typography, spacing, colors, shadow elevations, motion) is deferred to the design phase; these are *layout and information-architecture* mockups only.
>
> Conventions: `█` = filled accent / selection highlight. `░` = secondary surface. `▌` = focus indicator on left edge of selected row. `•` = bullet/separator dot. `␥` = panic hotkey-style glyph (placeholder).

### 11b.1 Menu-bar Icon States

```
Idle:        ┌─────────────────┐
             │ … ⌘ 100% [bat] [CN] │   ← [CN] is the app icon, monochrome, template-tinted
             └─────────────────┘

Capturing:   [CN]·   (subtle pulsing dot, ~150ms, only when a new item is committed)

Locked:      [CN]L   (small lock overlay; only shown when idle-auto-lock is active)

Sync busy:   [CN]↻   (rotating arrow overlay, only visible while CloudKit is pushing)
```

Click opens a **menu** (the panel itself uses ⌥⌘V):

```
┌────────────────────────────────────────┐
│  CopyNest · 25 items                   │
│  ────────────────────────────────────  │
│  Open history…              ⌥⌘V        │
│  Lock now                   ⌃⌥⌘L       │
│  Pause capture                         │
│  ────────────────────────────────────  │
│  iCloud Sync: Up to date               │
│  Last sync: 12 sec ago • 3 devices     │
│  ────────────────────────────────────  │
│  Settings…                  ⌘,         │
│  About CopyNest                        │
│  Quit                       ⌘Q         │
└────────────────────────────────────────┘
```

---

### 11b.2 The ⌥⌘V Panel: Default View

Floating borderless `NSPanel`, ~520 × 560 pt, opens centered above the active app, follows the active screen on multi-monitor setups. Vibrancy material behind translucent surfaces.

```
┌──────────────────────────────────────────────────────────┐
│  [search]  Search history…                       ⌥⌘V X   │  ← header, focus on open
├──────────────────────────────────────────────────────────┤
│  All  ·  Text  ·  Links  ·  Images  ·  Code  ·  Secrets  │  ← category pills
├──────────────────────────────────────────────────────────┤
│▌[T]  "Hey team. Pushed the fix for the rate-limiter…"    │  ← SELECTED (▌ marker)
│      Slack          ·  2 min ago        ·  324 B  ·  ↩ │
├──────────────────────────────────────────────────────────┤
│ [L]  https://github.com/virtualvfix/CopyNest/pull/42     │
│      Firefox        ·  4 min ago        ·  48 B          │
├──────────────────────────────────────────────────────────┤
│ [I]  ┌──────┐                                            │
│      │░░░░░░│  IMG_2841.png · 1024 × 768 · 412 KB        │
│      │░░░░░░│  Screenshot     ·  11 min ago              │
│      └──────┘                                            │
├──────────────────────────────────────────────────────────┤
│ [S]  •••••••••••••••••• (credential, 24 chars)           │
│      1Password      ·  18 min ago  ·  expires in 42s     │
├──────────────────────────────────────────────────────────┤
│ [pin] [C]  `git rebase -i HEAD~5`                        │
│            Terminal       ·  yesterday    ·  pinned      │
├──────────────────────────────────────────────────────────┤
│ [#]  #FF6B35                                             │
│      Figma          ·  2d ago           ·  swatch        │
└──────────────────────────────────────────────────────────┘
│  ↩ paste  ·  ⌥↩ paste as text  ·  ⌘P pin  ·  ⌫ delete    │  ← footer, contextual help
│                              25 items · 1.2 MB · Synced  │
└──────────────────────────────────────────────────────────┘
```

**Notes on the row design:**
- Left column: type tag. `[T]` text, `[L]` link, `[I]` image, `[S]` secret/credential, `[C]` code, `[#]` color, `[F]` file.
- Pinned items get an extra `[pin]` tag before the type tag.
- Right column shows source app icon + name, relative time, and either size or TTL countdown.
- The credential row shows **only metadata** by default. To reveal: focus the row and press `⌘R` → Touch ID sheet → contents shown until panel closes.
- Image rows include an inline thumbnail (max 64 × 64 pt) with EXIF stripped.

---

### 11b.3 Search-Active State

```
┌──────────────────────────────────────────────────────────┐
│  [search]  rate-limit|                            ⌥⌘V X  │  ← user typing, cursor at |
├──────────────────────────────────────────────────────────┤
│  All (3)  ·  Text (2)  ·  Code (1)                       │  ← live counts
├──────────────────────────────────────────────────────────┤
│▌[T]  "pushed the fix for the **rate-limit**er retry…"    │  ← match highlighted **bold**
│      Slack          ·  2 min ago                         │
├──────────────────────────────────────────────────────────┤
│ [C]  `RATE_LIMIT_PER_MIN = 60`                           │
│      VS Code        ·  3h ago                            │
├──────────────────────────────────────────────────────────┤
│ [T]  "ratelimiter.go: drop the leaky-bucket, use…"       │
│      VS Code        ·  yesterday                         │
└──────────────────────────────────────────────────────────┘
│  ↩ paste  ·  ⌘F clear search  ·  ⎋ close panel           │
└──────────────────────────────────────────────────────────┘
```

Search is **substring + token + fuzzy**, runs against FTS5 over decrypted text + OCR'd image text + source app name + tags. Subsecond on 5000 items.

---

### 11b.4 Preview Pane (peek)

Press **Space** on any row to expand a preview without leaving the panel:

```
┌──────────────────────────────────────────────────────────┐
│  [search]  Search history…                       ⌥⌘V X   │
├──────────────────────────────────────────────────────────┤
│▌[T]  "Hey team. Pushed the fix for the rate-limiter…"    │
├──────────────────────────────────────────────────────────┤
│  ┌────────────────────────────────────────────────────┐  │
│  │  Hey team. Pushed the fix for the rate-limiter     │  │
│  │  retry storm. PR is up:                            │  │
│  │  https://github.com/virtualvfix/CopyNest/pull/42   │  │
│  │  Reviews welcome before EOD.                       │  │
│  │                                                    │  │
│  │  Maxim                                             │  │
│  │                                                    │  │
│  │  ─────                                             │  │
│  │  324 bytes · UTF-8 plain text + RTF                │  │
│  │  Source: Slack (com.tinyspeck.slackmacgap)         │  │
│  │  Captured: 2026-05-16 14:32:08                     │  │
│  │  TTL: 7 days (default)                             │  │
│  └────────────────────────────────────────────────────┘  │
└──────────────────────────────────────────────────────────┘
│  ↩ paste  ·  ⌥↩ paste as text  ·  Space close preview    │
└──────────────────────────────────────────────────────────┘
```

---

### 11b.5 Row Action Menu (right-click / ⌃click / `⌘.`)

```
                          ┌──────────────────────────────────┐
                          │  Paste                       ↩   │
                          │  Paste as plain text         ⌥↩   │
                          │  Copy to clipboard (don't paste)  │
                          │  ─────────────────────────────── │
                          │  Pin                         ⌘P   │
                          │  Add tag…                         │
                          │  Set TTL…                         │
                          │  Move to Secure                   │
                          │  ─────────────────────────────── │
                          │  Edit before paste…          ⌘E   │
                          │  Save to file…                    │
                          │  Open URL                    ⌘↩   │
                          │  ─────────────────────────────── │
                          │  Never capture from "Slack"       │
                          │  Show details                     │
                          │  ─────────────────────────────── │
                          │  Delete from history         ⌫    │
                          └──────────────────────────────────┘
```

---

### 11b.6 Screen-Recording Masked Mode

When `SCStream`/`CGDisplayStream` is detected as active, the panel switches to masked mode automatically:

```
┌──────────────────────────────────────────────────────────┐
│  [search]  Search history…                       ⌥⌘V X   │
├──────────────────────────────────────────────────────────┤
│  Recording detected. Contents hidden.                    │
├──────────────────────────────────────────────────────────┤
│▌[T]  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ (text · 324 B)       │
│      Slack          ·  2 min ago                         │
├──────────────────────────────────────────────────────────┤
│ [L]  ▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓▓ (link)                       │
│      Firefox        ·  4 min ago                         │
├──────────────────────────────────────────────────────────┤
│ [I]  ┌──────┐                                            │
│      │ ▓▓▓▓ │  Hidden while recording                    │
│      └──────┘  Screenshot   ·  11 min ago                │
└──────────────────────────────────────────────────────────┘
│  Press Touch ID to reveal an item                        │
└──────────────────────────────────────────────────────────┘
```

This is independent of `NSWindow.sharingType = .none`. The panel itself does not appear in the recording, but if the user deliberately shares their screen and brings the panel up, masked mode protects them from accidentally leaking history.

---

### 11b.7 Onboarding Flow

Four screens, hard-coded order. Pasteboard prompt is mandatory; Accessibility prompt is recommended but skippable.

#### Screen 1: Welcome

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                      [CN]                                │
│                                                          │
│             Welcome to CopyNest                          │
│                                                          │
│   A private clipboard history for your Mac.              │
│   Press ⌥⌘V anywhere to open it.                         │
│                                                          │
│   • Encrypted on disk with a key only your Mac holds     │
│   • Credentials are masked or skipped automatically      │
│   • Syncs end-to-end encrypted to iPhone and iPad        │
│                                                          │
│                                                          │
│                              ┌───────────────┐           │
│                              │   Continue →  │           │
│                              └───────────────┘           │
│                                                          │
│                   Step 1 of 4 · ● ○ ○ ○                  │
└──────────────────────────────────────────────────────────┘
```

#### Screen 2: Pasteboard Permission (mandatory)

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                      [CN]+OK                             │
│                                                          │
│         Allow CopyNest to read your clipboard            │
│                                                          │
│   macOS will ask for permission to read the clipboard.   │
│   This is the only way a clipboard manager can work.     │
│                                                          │
│   Choose **Always Allow** in the prompt that             │
│   appears next.                                          │
│                                                          │
│   CopyNest does not read the clipboard unless you        │
│   copy something. The OS enforces this.                  │
│                                                          │
│                              ┌───────────────┐           │
│                              │ Show prompt → │           │
│                              └───────────────┘           │
│                                                          │
│                   Step 2 of 4 · ● ● ○ ○                  │
└──────────────────────────────────────────────────────────┘
```

After "Show prompt", macOS itself draws the system alert. On dismissal the app reads `accessBehavior` and either continues or shows an "Always Allow required, try again" re-prompt screen.

#### Screen 3: Accessibility / One-Key Paste (recommended)

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                  [keyboard] [bolt]                       │
│                                                          │
│         Enable one-key paste                             │
│         (recommended)                                    │
│                                                          │
│   Pick an item from CopyNest and it pastes into the     │
│   active app, matching Windows ⊞-V behavior.            │
│                                                          │
│   Requires the **Accessibility** permission in System    │
│   Settings, because it sends a ⌘V keystroke to the app   │
│   you were just typing in.                               │
│                                                          │
│   That keystroke is the only thing it uses.              │
│                                                          │
│              ┌───────────────┐ ┌───────────────┐         │
│              │ Skip for now  │ │  Open System… │         │
│              └───────────────┘ └───────────────┘         │
│                                                          │
│                   Step 3 of 4 · ● ● ● ○                  │
└──────────────────────────────────────────────────────────┘
```

"Open System…" triggers `NSWorkspace.shared.open(URL("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility"))` *after* a `AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt: true])` call so the user only sees one redirect.

"Skip for now" is plain text styled, not a button. The **primary CTA stays "Open System…"** to follow the on-by-default decision. A skipped onboarding shows a one-time hint in the panel footer the next time it opens: "Enable one-key paste in Settings".

#### Screen 4: iCloud Sync (recommended, fully skippable)

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                  [cloud] [lock]                          │
│                                                          │
│           Sync to iPhone, iPad, and other Macs           │
│                                                          │
│   End-to-end encrypted through your iCloud account.      │
│   The contents are unreadable to CopyNest, to Apple,     │
│   and to anyone but you.                                 │
│                                                          │
│   A sync passphrase is set next, which never leaves      │
│   your device unwrapped.                                 │
│                                                          │
│              ┌───────────────┐ ┌───────────────┐         │
│              │ Not now       │ │  Set up Sync  │         │
│              └───────────────┘ └───────────────┘         │
│                                                          │
│                   Step 4 of 4 · ● ● ● ●                  │
└──────────────────────────────────────────────────────────┘
```

---

### 11b.8 Settings Window

Standard macOS preferences window (toolbar at top, single-pane content). 580 × 480 pt, resizable.

```
┌──────────────────────────────────────────────────────────┐
│  Gen.  Cap.  Sec.  Sync  Keys  Appr.  About              │
├──────────────────────────────────────────────────────────┤
│                                                          │
│   General                                                │
│                                                          │
│   ☑  Launch CopyNest at login                            │
│   ☑  Show menu-bar icon                                  │
│   ☑  Start panel in search-focused mode                  │
│                                                          │
│   ─────────────────────────────────────────              │
│                                                          │
│   When I pick an item:                                   │
│   ●  Auto-paste into the active app                      │
│   ○  Copy to clipboard, I'll press ⌘V                    │
│                                                          │
│   Auto-paste requires the Accessibility permission.      │
│      Status: Granted    [ Open System Settings… ]        │
│                                                          │
│   ─────────────────────────────────────────              │
│                                                          │
│   Default category for unrecognized copies:              │
│   [ Text  ▾ ]                                            │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

#### Settings → Capture

```
┌──────────────────────────────────────────────────────────┐
│   Capture                                                │
│                                                          │
│   History size:                                          │
│   ├─●──────────────────────────────────┤  25 items       │
│   25                                  5000               │
│   Pinned items don't count toward this limit.            │
│                                                          │
│   Maximum image size:  [ 10 ▾ ] MB                       │
│   Larger images will be skipped with a brief notice.     │
│                                                          │
│   ─────────────────────────────────────────              │
│                                                          │
│   Never capture from these apps:                         │
│   ┌────────────────────────────────────────┐             │
│   │  1Password                           ⊖ │             │
│   │  Bitwarden                           ⊖ │             │
│   │  Loom (screen recorder)              ⊖ │             │
│   └────────────────────────────────────────┘             │
│   [ + Add app… ]                                         │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

#### Settings → Security

```
┌──────────────────────────────────────────────────────────┐
│   Security                                               │
│                                                          │
│   Auto-lock after:  [ 5 minutes ▾ ]   idle               │
│                                                          │
│   ☑  Require Touch ID to open the panel                  │
│   ☑  Require Touch ID to reveal credential rows          │
│   ☑  Mask history while screen recording is active       │
│                                                          │
│   Panic hotkey:  [ ⌃⌥⌘L ]   [ Change… ]                  │
│   Instantly wipes in-memory contents and re-locks.       │
│                                                          │
│   ─────────────────────────────────────────              │
│                                                          │
│   Per-category retention (TTL):                          │
│                                                          │
│   Text          [ 7 days   ▾ ]                           │
│   Links         [ 30 days  ▾ ]                           │
│   Images        [ 24 hours ▾ ]                           │
│   Code          [ 7 days   ▾ ]                           │
│   Credentials   [ 60 sec   ▾ ]      (masked in list)     │
│   Colors        [ Forever  ▾ ]                           │
│                                                          │
│   [ Rotate encryption key… ]   [ Wipe all history… ]     │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

#### Settings → Sync

```
┌──────────────────────────────────────────────────────────┐
│   iCloud Sync                                            │
│                                                          │
│   ●  Sync is ON                                          │
│                                                          │
│   This Mac:        MacBook Pro 16″ (you, primary)        │
│   Other devices:   iPhone 17 Pro          (5 min ago)    │
│                    iPad Air M4            (yesterday)    │
│                                                          │
│   [ Add another device… ]    [ Remove a device… ]        │
│                                                          │
│   ─────────────────────────────────────────              │
│                                                          │
│   Categories to sync:                                    │
│   ☑  Text   ☑  Links   ☑  Images                         │
│   ☑  Code   ☐  Credentials   ☑  Colors                   │
│                                                          │
│   ─────────────────────────────────────────              │
│                                                          │
│   Sync passphrase:  •••••••••••••   [ Change… ]          │
│   Last sync: 12 seconds ago                              │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

#### Settings → Keyboard

```
┌──────────────────────────────────────────────────────────┐
│   Keyboard                                               │
│                                                          │
│   Open history panel       [ ⌥⌘V ]    [ Record new… ]    │
│   Lock now (panic)         [ ⌃⌥⌘L ]   [ Record new… ]    │
│   Pause capture            [ —    ]   [ Record new… ]    │
│   Toggle plain-text mode   [ ⌥⌘T ]    [ Record new… ]    │
│                                                          │
│   ─────────────────────────────────────────              │
│                                                          │
│   In the panel:                                          │
│   ↩         Paste selected item                          │
│   ⌥↩        Paste as plain text                          │
│   Space     Show preview                                 │
│   ⌘P        Pin / unpin                                  │
│   ⌫         Delete                                       │
│   ⌘R        Reveal credential                            │
│   ⌘F        Focus search                                 │
│   ⌘1-9      Paste Nth item                               │
│   ⎋         Close panel                                  │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

---

### 11b.9 Lock / Touch ID Reveal

When `requireTouchIDOnOpen` is on, the panel opens locked:

```
┌──────────────────────────────────────────────────────────┐
│                                                          │
│                      [lock]                              │
│                                                          │
│                 CopyNest is locked                       │
│                                                          │
│            Touch ID to view history                      │
│                                                          │
│           or type your Mac password                      │
│           ┌────────────────────────┐                     │
│           │                        │                     │
│           └────────────────────────┘                     │
│                                                          │
│                                                          │
└──────────────────────────────────────────────────────────┘
```

Inline reveal for a single credential row (panel itself stays unlocked):

```
┌──────────────────────────────────────────────────────────┐
│▌[S]  •••••••••••••••••• (credential, 24 chars)           │
│      1Password      ·  18 min ago  ·  expires in 42s     │
│      ┌────────────────────────────────────────────────┐  │
│      │  Touch ID to reveal this item                  │  │
│      │  [ Cancel ]                        [ Reveal ]  │  │
│      └────────────────────────────────────────────────┘  │
├──────────────────────────────────────────────────────────┤
```

---

### 11b.10 iOS Companion (sketch)

iPhone, portrait, share-sheet-style modal launched from the keyboard extension or from the app icon:

```
┌────────────────────────┐
│ ▔▔▔▔▔                  │   ← handle
│                        │
│  CopyNest              │
│  ──────────────        │
│  Search…               │
│  ──────────────        │
│ ▌[T] "Hey team. pus…"  │
│  ──────────────        │
│  [L] github.com/…/42   │
│  ──────────────        │
│  [I] ░░ IMG_2841.png  │
│  ──────────────        │
│  [S] ••• (credential)  │
│      expires 42 s      │
│  ──────────────        │
│  [pin] [C] `git reb…`  │
│  ──────────────        │
│                        │
│  Synced                │
│                        │
│  [ Paste into app ]    │
└────────────────────────┘
```

Selecting a row writes it to `UIPasteboard.general` and dismisses the sheet — the focused field in the underlying app then accepts a normal long-press paste. iOS does not allow synthesized paste keystrokes.

---

## 12. Verification Plan

Design-phase verification (before implementation):

1. **API feasibility prototype** (≤ 50 LOC, disposable): poll `changeCount`, call the macOS 26 `detect` API, exercise `accessBehavior` — confirm the no-byte-read path actually avoids the privacy alert on Tahoe.
2. **Sandbox entitlements rehearsal**: empty Xcode project with the §7.5 entitlement set, confirm App Store Connect's validator accepts it; same for Developer ID + notarytool.
3. **SQLCipher + GRDB build**: confirm Hardened Runtime + Sandbox produce a working encrypted SQLite under both Apple silicon and Intel Tahoe.
4. **CloudKit schema** authored and approved in CloudKit Dashboard before app code begins.
5. **Pasteboard fixture harness** stub: a list of payloads + expected RedactionRule outcomes, signed off by the user before classifier implementation.
6. **Threat-model review** (§6.1) signed off by the user.
7. **Design walkthrough** against the differentiation matrix in §4.2 — each row a checklist item.

---

## 13. Sources

- [Office Watch — macOS 26 clipboard history](https://office-watch.com/2025/macos-26-clipboard-history/)
- [MacRumors — Tahoe 26.1 expanded Spotlight clipboard settings](https://www.macrumors.com/2025/11/04/more-spotlight-clipboard-settings-macos-26-1/)
- [Clipboard Extension — Tahoe clipboard history review](https://clipboardextension.com/articles/macos-tahoe-clipboard-history-review)
- [9to5Mac — macOS 16 clipboard privacy protection](https://9to5mac.com/2025/05/12/macos-16-clipboard-privacy-protection/)
- [MacRumors — Apple to block apps from secretly accessing clipboard](https://www.macrumors.com/2025/05/12/apple-mac-apps-clipboard-change/)
- [Michael Tsai — Pasteboard Privacy Preview in macOS 15.4](https://mjtsai.com/blog/2025/05/12/pasteboard-privacy-preview-in-macos-15-4/)
- [SecurityOnline — iOS-style clipboard permissions on macOS](https://securityonline.info/macos-16-to-get-ios-style-clipboard-permissions-for-enhanced-privacy/)
- [nspasteboard.org — pasteboard convention types](http://nspasteboard.org/)
- [Bitwarden desktop #350 — concealed type on macOS](https://github.com/bitwarden/desktop/issues/350)
- [Maccy — open-source reference clipboard manager](https://github.com/p0deje/Maccy)
- [SaneClip — privacy-first reference](https://github.com/sane-apps/SaneClip)
- [Zetetic — SQLCipher on Apple platforms](https://www.zetetic.net/sqlcipher/sqlcipher-apple/)
- [Apple — Keychain data protection](https://support.apple.com/guide/security/keychain-data-protection-secb0694df1a/web)
- [Windows Forum — Win+V privacy](https://windowsforum.com/threads/windows-11-clipboard-history-privacy-use-win-v-safely-with-sync-off-or-manual.409205/)
- [Aditya Sharma — Enhancing Clipboard Privacy in Windows 11](https://www.adityasharma.ai/enhancing-clipboard-privacy-in-windows-11/)
- [lapcatsoftware — making my app worse because of macOS privacy protections](https://lapcatsoftware.com/articles/2025/5/3.html)
