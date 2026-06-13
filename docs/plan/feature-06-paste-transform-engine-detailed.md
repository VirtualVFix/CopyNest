# Feature 06 · Paste transform engine: detailed implementation plan

**Track:** Feature  **Order:** 14  **Status:** Done (2026-06-13)  **Depends on:** infra-02 (the `PasteRequest` + `concealed` flag + `PasteCoordinator` paste path), feature-05 (the `deliverGated` funnel, `isSecretShaped`, `isLocked`, the credential gate the transform must sit behind AND never run for), ui-07 (the `RowMenuModel` + `performMenuAction` dispatch + the HIDDEN "Paste with transform" entry this plan fills in), fix-02/fix-03 (the `pasteRequest(for:now:)` expiry gate + injected-clock determinism), infra-01 (the `SettingsStore` JSON-persistence pattern the transform store reuses)
**Companion to:** `docs/plan/feature-06-paste-transform-engine.md` (the 5 steps + done-criteria)

This is the implementation-ready plan against HEAD (1946941). It names the exact files, the
transform model and its pure built-ins, the JSContext sandbox and its REAL watchdog (the
`JSContextGroupSetExecutionTimeLimit` C-API, not a fake), the one security invariant that maps
to a done-criterion, the transform store and its source-app rules, and the precise slot in the
paste path the engine occupies. One sentence frames the design: **a `TransformEngine` (off the
main actor, Core) turns one plain-text string into another, the common case running pure Swift
built-ins that never touch JavaScriptCore, the user-script case running in a hard-sandboxed fresh
`JSContext` built from a `JSContextGroupRef` whose execution-time-limit watchdog aborts a runaway,
and the whole engine is bypassed ENTIRELY for any `concealed` paste so a credential's original
plaintext is what reaches the pasteboard, ConcealedType intact.** The transform runs on the
already-decrypted copy at paste time only; its output is in-memory, plain-text-only, never stored,
never logged. History keeps the original ciphertext, untouched.

## Overview

What exists at HEAD that this plan builds on:

- **The paste path is a three-hop chain** (infra-02 + feature-05): the VM's `pasteSelected` /
  `pasteRow(at:)` / `pasteRow(id:)` all funnel through `requestPaste` →
  `deliverGated(id:reason:deliver:)` (the credential gate) → `onPaste(id, asPlainText)` →
  `AppDelegate.paste(rowID:asPlainText:)`. The AppDelegate end is where the row is actually
  decrypted: `query.pasteRequest(for: rowID)` returns a `PasteRequest` (or nil at a TTL boundary),
  then `pasteCoordinator.paste(request, mode:, autoPasteEnabled:)` writes the pasteboard and
  optionally synthesizes ⌘V. **The transform slots into the AppDelegate hop**, after the decrypt
  and the credential gate, before the pasteboard write.
- **`PasteRequest` already carries the secrecy flag** (`PasteCoordinator.swift`):
  `concealed: Bool`, set by `pasteRequest(for:now:)` from `shouldMaskPreview(...)` (the
  credential / redacted / shaped-label gate). `writeToPasteboard` stamps
  `org.nspasteboard.ConcealedType` whenever `concealed` is set. **A `concealed` request is the
  exact thing the transform must never touch.**
- **The credential gate is `deliverGated`** (feature-05, generalized by ui-07): a secret-shaped
  row with `requireTouchIDForCredentials` on must pass `AuthGating` before `onPaste`/`onCopy`
  fires; a revealed row skips the second prompt; a nil gate fails closed. The transform decision
  happens AFTER this gate passes (so a transformed credential paste would have authed), but the
  concealed-skip means a credential is never transformed in the first place. The two guards are
  independent and both hold.
- **`RowMenuModel` is the one menu source** (ui-07): `sections(for:isLocked:)` returns the menu
  as data; `performMenuAction` is the single dispatch into VM methods. ui-07 deliberately did NOT
  model a "Paste with transform" entry (its `testUnbuiltEntriesAreAbsent` asserts the title is
  absent, and its own comment says "feature-06 will deliberately break this"). This plan adds the
  entry and its dispatch.
- **`AppSettings` field-addition is a settled 3-place pattern** (feature-02 / infra-01): append
  to the memberwise init WITH a default, add to `init(from:)` via `decodeIfPresent ?? fallback`,
  add to `.default`. `SettingsStore` round-trips the whole struct through UserDefaults JSON.
- **No `Transform/` directory exists; no `JavaScriptCore`/`JSContext` import exists anywhere**
  (both confirmed at HEAD). This is greenfield Core code plus three small wiring edits.
- **`JavaScriptCore` is a system framework**, available on macOS 15 and 26 with no entitlement
  (`feature-implementation.md` §3 row; §4 risk row), auto-linked by SPM on `import JavaScriptCore`.
  `feature-implementation.md` §8's flow diagram already places the transform after the
  credential/concealed check and before the pasteboard write, which is exactly the slot below.

The binding rules this plan inherits:

- **feature-05 / ui-07:** `isSecretShaped` is THE secret-shape predicate; the credential gate is
  `deliverGated`; security-state guards live at the data entry point, not only at UI callers (the
  S1 lesson). The transform adds its own data-entry guard (`!request.concealed`) at the engine and
  defense-in-depth at the caller.
- **infra-02:** any pasteboard write of a secret stamps ConcealedType and reports its changeCount
  to the poller skip. The transform produces only non-secret output (a concealed row is never
  transformed), so a transformed write is a normal non-concealed write; the original concealed path
  is untouched.
- **fix-02/fix-03:** `pasteRequest(for:now:)` is the expiry-gated, `concealed`-flagged decrypt for
  paste; the injected clock makes every async flow deterministic; zero sleeps in tests.
- **CLAUDE.md §6:** plaintext never leaves the device; no telemetry carries content; encrypt at
  rest. The transform reads decrypted text already in memory for the paste, produces more
  in-memory text, writes it to the (local) pasteboard, and persists nothing.

### The eight decisions, locked

1. **`Transform` is an enum, `apply` throws, built-ins are pure Swift.** `TransformID`
   (string-backed, `Codable`) identifies a transform; the built-ins are cases of a `BuiltinTransform`
   enum, each a named pure `(String) throws -> String` (throwing only for the decoders, which can
   fail on bad input). They take NO `JSContext`: the common path (strip whitespace, plain-text,
   smart→straight quotes, JSON pretty/minify, base64 enc/dec, URL decode) never constructs a
   JavaScriptCore object. A user JS transform is a separate `UserScript` value (id + name + source
   + `enabled`), run through the JS path. `TransformEngine.apply(_ transform:, to:)` dispatches:
   built-in → the pure function; user script → the sandboxed JSContext.
2. **The JSContext sandbox is "add nothing", and the watchdog is the real C-API.** A fresh
   `JSContext` per run, built from a fresh `JSContextGroupRef` via `JSGlobalContextCreateInGroup`
   so the group's execution-time-limit watchdog applies. The defense against `require`/`fetch`/
   `process`/filesystem/network is that a bare `JSContext` HAS none of those globals (they are
   Node/browser host objects; JavaScriptCore ships none), and we add no host object: only the
   user's `source` and the input string go in, only a string comes out, validated to be a string.
   The watchdog is `JSContextGroupSetExecutionTimeLimit(group, 0.2, callback, ctx)` returning
   `true` from the callback to abort a runaway after ~200 ms; a runaway yields a thrown error, not
   a hang. The engine runs off `@MainActor` (its own actor / a detached task); `Transform`,
   `UserScript`, and the engine are `Sendable`; a transform is never `@MainActor`.
3. **THE security invariant: `concealed` is never transformed.** A `PasteRequest` with
   `concealed == true` bypasses the engine ENTIRELY; the original plaintext pastes unmodified with
   ConcealedType intact. The guard sits in TWO places: the engine entry refuses to transform a
   credential-flagged input (`TransformEngine.transformedPaste(...)` takes the `concealed` flag and
   returns the original `PasteRequest` untouched when set), AND the AppDelegate caller checks
   `!request.concealed` before even asking for a transform. Plus: imported user scripts start
   `enabled == false`; transform output NEVER persists (the stored clip is the original ciphertext;
   the transform runs on the decrypted copy at paste time only, in memory); even a NON-concealed
   row's transformed output is in-memory-only and never logged.
4. **The transform store is a separate persisted JSON, not a field-bloat on `AppSettings`.**
   `TransformStore` (Core/Storage) round-trips a `TransformConfig` value through UserDefaults JSON,
   exactly like `SettingsStore`. `TransformConfig` holds the user scripts (`[UserScript]`, each
   `enabled` defaulting false) and the per-source-app rules (`[sourceBundleID: TransformID]`). It
   lives outside `AppSettings` because it is a list-shaped, manager-edited document (the ux #12
   "Transforms" window), not a flat toggle; keeping it separate also means a corrupt transforms blob
   degrades to "no transforms" without touching the rest of settings. Default: no rules, all
   built-ins available, no user scripts (so JS never runs until a user adds AND enables one).
5. **The paste-path wiring is one new AppDelegate path; the transform yields plain-text-only.**
   `AppDelegate.paste(rowID:asPlainText:)` gains a `transform: TransformID?` parameter (nil = the
   plain paste, exactly today's behavior). When a transform is requested (a manual menu pick) OR a
   source-app rule matches the row's `sourceBundleID` AND `!request.concealed`, the AppDelegate
   runs `engine.apply` off-main on `request.plainText`, builds a NEW `PasteRequest` carrying ONLY
   the transformed text as plain text (`concealed: false`, same `sourceBundleID`, formats dropped to
   `[plain]`), and writes that. **A transformed paste is plain-text-only**: the transform operated
   on the plain-text string, so the original `rtf`/`html`/image formats no longer match the bytes
   and must not ride along. The original request's other formats are simply not carried.
6. **The ui-07 menu gains a "Paste with transform" submenu.** `RowMenuModel.sections` adds a
   submenu parent listing the available transforms (built-ins, plus enabled user scripts), each
   child dispatching `performMenuAction(.pasteWithTransform(id))`. The entry is HIDDEN for
   concealed/secret-shaped rows (a credential cannot be transformed, so do not offer it) and while
   locked (the whole menu is already empty then). The VM gains `pasteWithTransform(rowID:transform:)`
   routed through the same `deliverGated`/`onPaste` seam, extended to carry the transform id.
7. **App Store 2.5.2 passes for the stated reasons.** `JSContext` is an in-process Apple system
   framework. No code is downloaded and run as the app; user scripts are user-authored local text
   shown in the manager; there is no shell-out (the App Sandbox forbids it anyway); the transform
   only reshapes pasted text and does not change the app's purpose. This is exactly the
   `feature-implementation.md` §4 framing ("Scripts run in Apple's JavaScriptCore sandbox ... never
   fetched by default ... do not change the app's purpose. Imported scripts start disabled and show
   their source.").
8. **v1 is one transform per paste, built-ins + user JS, no chaining, no remote.** A paste applies
   exactly one transform (a manual pick or a matched rule), never a pipeline (named in Non-goals).
   Remote/downloaded scripts are NEVER supported, in v1 or ever (the §4 security position). The
   `Transform ▾` preview-pane button and the inline row wand from ux #12 are deferred (the row-menu
   entry + the `⌥⌘↩` "paste with last transform" hotkey land here; the pane button and wand are
   their own UI surface). The "last transform" memory for `⌥⌘↩` is the most-recently-applied
   `TransformID`, in-memory for the session (Non-goals: no persisted "last transform").

## The built-in transforms, exactly

Each is a pure `(String) throws -> String`. Throwing applies only where input can be malformed
(base64 decode, URL decode, JSON re/format); the rest cannot fail. None constructs a `JSContext`.

| id (`TransformID.rawValue`) | Title | Behavior | Throws? |
|---|---|---|---|
| `builtin.trimWhitespace` | Trim & collapse whitespace | Trim ends; collapse internal runs of spaces/tabs to one space per line; preserve line breaks. The ux #12 headline case (console-injected spacing) | no |
| `builtin.stripRichText` | Strip rich text (plain text) | Identity on the plain-text string (the rich formats are dropped by the plain-text-only write itself; this transform is the explicit "I want plain text" pick) | no |
| `builtin.straightQuotes` | Smart → straight quotes | Map `“`/`”` → `"`, `‘`/`’` → `'`, and the en/em dashes are left alone (out of scope) | no |
| `builtin.jsonPretty` | JSON pretty-print | Parse with `JSONSerialization`, re-serialize `.prettyPrinted` (+ `.sortedKeys` for determinism) | yes (invalid JSON) |
| `builtin.jsonMinify` | JSON minify | Parse, re-serialize with no options (compact) | yes (invalid JSON) |
| `builtin.base64Encode` | Base64 encode | `Data(text.utf8).base64EncodedString()` | no |
| `builtin.base64Decode` | Base64 decode | `Data(base64Encoded:)` → UTF-8 string; throw on non-base64 or non-UTF-8 bytes | yes |
| `builtin.urlDecode` | URL decode | `removingPercentEncoding`; throw if nil | yes |

A throwing transform that fails leaves the paste as the ORIGINAL (the AppDelegate catches and falls
back to the untransformed request; the disappearance of the expected cleanup is the only feedback,
no alert), so a bad-JSON clip pasted through the JSON transform still pastes, unmodified.

## Files to change

| File | Change |
|---|---|
| `Sources/CopyNestCore/Transform/Transform.swift` **(new)** | `TransformID` (string-backed `Codable`), `BuiltinTransform` (the 8 pure cases + `apply`/`title`/`id`), `UserScript` (id/name/source/enabled), `Transform` (the `.builtin` / `.userScript` sum + `displayTitle`), all `Sendable` |
| `Sources/CopyNestCore/Transform/TransformEngine.swift` **(new)** | the `actor TransformEngine`: `apply(_:to:) async throws -> String` (built-in → pure fn; user script → the sandboxed JSContext + watchdog), and `transformedPaste(_ request: PasteRequest, transform:) async -> PasteRequest` (THE concealed guard + the plain-text-only rebuild + the fall-back-to-original on failure) |
| `Sources/CopyNestCore/Storage/TransformStore.swift` **(new)** | `TransformConfig` (scripts + `[bundleID: TransformID]` rules, `Codable`) + `TransformStore` (`save`/`load` JSON via UserDefaults, `.v1` key, degrade-to-empty), mirroring `SettingsStore` |
| `Sources/CopyNestUI/Panel/RowMenuModel.swift` | `RowMenuAction.pasteWithTransform(TransformID)`; a "Paste with transform" submenu parent (children = available transforms) added to `sections`, hidden for secret-shaped rows; the model takes a new `transforms: [Transform]` input (the available list) |
| `Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift` | `pasteWithTransform(rowID:transform:)` (routes through `deliverGated` → a transform-carrying `onPaste`); `availableTransforms` published list; `lastTransformID` (session memory for ⌥⌘↩); the `.pasteWithTransform` case in `performMenuAction`; `onPaste` widened to `(UUID, Bool, TransformID?)` |
| `Sources/CopyNestUI/Panel/HistoryPanelView.swift` | `⌥⌘↩` key → `pasteSelected(asPlainText:false, transform: lastTransformID)` (no-op when no last transform); the `.contextMenu` + `presentActionMenu` pass `viewModel.availableTransforms` into `RowMenuModel.sections` |
| `Sources/CopyNestApp/AppDelegate.swift` | `paste(rowID:asPlainText:transform:)` gains the transform slot: resolve the transform (explicit pick or matched rule), guard `!request.concealed`, run `engine.transformedPaste`, write the result; build the `TransformEngine` + load `TransformStore` in `bootstrap`; widen the `onPaste` closure; pass `availableTransforms` to the VM |
| `Sources/CopyNestApp/Resources/CopyNest.entitlements` | (optional) document `com.apple.security.cs.allow-jit` as a commented forward-note; JIT is not required (interpreter fallback is fine for short transforms), no functional change |
| `Tests/CopyNestCoreTests/TransformBuiltinTests.swift` **(new)** | the 8 built-ins, pure-correct + throwing-on-bad-input (14 cases) |
| `Tests/CopyNestCoreTests/TransformEngineSandboxTests.swift` **(new)** | the REAL JSContext: a happy user script, a `while(true)` aborted within budget, no `fetch`/`require`/`process`, output-not-a-string rejected (8 cases) |
| `Tests/CopyNestCoreTests/TransformEngineConcealedTests.swift` **(new)** | the invariant: a `concealed` request returns the ORIGINAL bytes untransformed; a non-concealed one is rebuilt plain-text-only; a failing transform falls back to the original (5 cases) |
| `Tests/CopyNestCoreTests/TransformStoreTests.swift` **(new)** | round-trip, degrade-to-empty, rules + scripts-disabled-default (5 cases) |
| `Tests/CopyNestUITests/RowMenuModelTests.swift` | the transform submenu appears for a plain row, is hidden for a secret-shaped row, lists built-ins + enabled scripts only (4 cases); the ui-07 `testUnbuiltEntriesAreAbsent` is updated to drop "Paste with transform" from the hidden set |
| `Tests/CopyNestUITests/RowMenuActionTests.swift` | `.pasteWithTransform` routes through `deliverGated` and fires `onPaste` with the transform id; a secret-shaped row gates first; ⌥⌘↩ uses `lastTransformID` (5 cases) |

Untouched on purpose: `PasteCoordinator.swift` (it already writes any `PasteRequest`; the transform
hands it a plain-text-only one, no coordinator change), `HistoryQuery.swift` (the transform reads
the already-decrypted `request.plainText`; no new Core read), `CaptureCoordinator.swift` (transforms
are a paste-time concern, never capture-time), the predicate family (`shouldMaskPreview`/
`isSecretShaped` are reused, never forked).

## Implementation steps

### Step 1: `Transform.swift` (the model + the pure built-ins)

`Sources/CopyNestCore/Transform/Transform.swift`, GPL header as usual. No `JavaScriptCore` import
here: the built-ins are pure Foundation.

```swift
import Foundation

/// Stable identifier for a transform, used by rules, the menu, and the "last transform"
/// memory. Built-ins use a "builtin.*" namespace; a user script uses its UUID string.
public struct TransformID: Hashable, Codable, Sendable, RawRepresentable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public init(_ rawValue: String) { self.rawValue = rawValue }
}

/// The shipped, pure-Swift transforms. Each `apply` is a total or throwing function on a
/// String; NONE constructs a JSContext, so the common paste path never touches JavaScriptCore.
/// Throwing is reserved for inputs that can be malformed (the decoders, JSON re-format); the
/// caller falls back to the untransformed text on a throw.
public enum BuiltinTransform: String, CaseIterable, Sendable {
    case trimWhitespace, stripRichText, straightQuotes
    case jsonPretty, jsonMinify
    case base64Encode, base64Decode, urlDecode

    public var id: TransformID { TransformID("builtin.\(rawValue)") }

    public var title: String {
        switch self {
        case .trimWhitespace: return "Trim & collapse whitespace"
        case .stripRichText:  return "Strip rich text (plain text)"
        case .straightQuotes: return "Smart → straight quotes"
        case .jsonPretty:     return "JSON pretty-print"
        case .jsonMinify:     return "JSON minify"
        case .base64Encode:   return "Base64 encode"
        case .base64Decode:   return "Base64 decode"
        case .urlDecode:      return "URL decode"
        }
    }

    public func apply(_ input: String) throws -> String {
        switch self {
        case .trimWhitespace: return Self.trimAndCollapse(input)
        case .stripRichText:  return input            // the plain-text-only write drops rich formats
        case .straightQuotes: return Self.straighten(input)
        case .jsonPretty:     return try Self.reformatJSON(input, pretty: true)
        case .jsonMinify:     return try Self.reformatJSON(input, pretty: false)
        case .base64Encode:   return Data(input.utf8).base64EncodedString()
        case .base64Decode:   return try Self.base64Decode(input)
        case .urlDecode:      return try Self.urlDecode(input)
        }
    }

    /// Trim each line's ends and collapse internal space/tab runs to one space, keeping line
    /// breaks (the ux #12 console-paste case). Pure.
    static func trimAndCollapse(_ input: String) -> String {
        input.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            line.split(whereSeparator: { $0 == " " || $0 == "\t" })
                .joined(separator: " ")
        }.joined(separator: "\n")
    }

    static func straighten(_ input: String) -> String {
        var s = input
        for (curly, straight) in [("\u{201C}", "\""), ("\u{201D}", "\""),
                                  ("\u{2018}", "'"), ("\u{2019}", "'")] {
            s = s.replacingOccurrences(of: curly, with: straight)
        }
        return s
    }

    enum TransformError: Error { case badInput }   // a malformed decoder/JSON input

    static func reformatJSON(_ input: String, pretty: Bool) throws -> String {
        guard let data = input.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed])
        else { throw TransformError.badInput }
        let opts: JSONSerialization.WritingOptions = pretty ? [.prettyPrinted, .sortedKeys, .fragmentsAllowed]
                                                            : [.fragmentsAllowed]
        let out = try JSONSerialization.data(withJSONObject: obj, options: opts)
        guard let string = String(data: out, encoding: .utf8) else { throw TransformError.badInput }
        return string
    }

    static func base64Decode(_ input: String) throws -> String {
        guard let data = Data(base64Encoded: input.trimmingCharacters(in: .whitespacesAndNewlines)),
              let string = String(data: data, encoding: .utf8)
        else { throw TransformError.badInput }
        return string
    }

    static func urlDecode(_ input: String) throws -> String {
        guard let decoded = input.removingPercentEncoding else { throw TransformError.badInput }
        return decoded
    }
}

/// A user-authored JS transform: `function transform(input) { return ... }`. `enabled` starts
/// false on import (the §4 "imported scripts start disabled" rule); it runs through the
/// sandboxed JSContext only when enabled and explicitly picked or matched by a rule.
public struct UserScript: Identifiable, Hashable, Codable, Sendable {
    public let id: UUID
    public var name: String
    public var source: String
    public var enabled: Bool

    public init(id: UUID = UUID(), name: String, source: String, enabled: Bool = false) {
        self.id = id
        self.name = name
        self.source = source
        self.enabled = enabled
    }

    public var transformID: TransformID { TransformID(id.uuidString) }
}

/// What the menu, rules, and engine address: a built-in OR a user script. `displayTitle` drives
/// the menu labels; `id` drives rule matching and the "last transform" memory.
public enum Transform: Hashable, Sendable {
    case builtin(BuiltinTransform)
    case userScript(UserScript)

    public var id: TransformID {
        switch self {
        case .builtin(let b): return b.id
        case .userScript(let s): return s.transformID
        }
    }

    public var displayTitle: String {
        switch self {
        case .builtin(let b): return b.title
        case .userScript(let s): return s.name
        }
    }
}
```

Notes the implementer should not re-litigate: `stripRichText` is intentionally an identity on the
string, because the plain-text-only write (decision 5) is what actually strips rich formats; the
menu entry is the user's explicit "give me plain text" lever. JSON uses `.fragmentsAllowed` so a
bare string/number JSON value still round-trips. Quote-straightening leaves dashes alone on purpose
(an em-dash transform is its own opt-in, not bundled).

### Step 2: `TransformEngine.swift` (the JS sandbox + the real watchdog + the concealed guard)

`Sources/CopyNestCore/Transform/TransformEngine.swift`. This file imports `JavaScriptCore`. It is an
`actor` so it never runs on the main actor and a slow JS run cannot block the UI; `Transform` and
`PasteRequest` are `Sendable`, so they cross the boundary cleanly.

```swift
import Foundation
import CoreGraphics            // (only if needed; the watchdog C-API is in JavaScriptCore)
#if canImport(JavaScriptCore)
import JavaScriptCore
#endif

/// Runs one transform over one plain-text string, off the main actor. Built-ins are pure Swift
/// and never construct a JSContext; a user script runs in a hard-sandboxed fresh context whose
/// execution-time-limit watchdog aborts a runaway. The engine NEVER transforms a concealed
/// payload (the central security invariant, see transformedPaste); it persists nothing and logs
/// no content.
public actor TransformEngine {
    public enum EngineError: Error { case notAString, aborted, scriptThrew(String) }

    /// The user scripts available to run by id. The store hands these in; the engine looks a
    /// user-script id up here. Built-ins need no lookup.
    private var userScripts: [TransformID: UserScript]

    /// Wall-clock budget for a user script before the watchdog aborts it. ~200 ms is generous
    /// for a string reshape and short enough that a runaway is interrupted promptly.
    public static let scriptTimeLimit: TimeInterval = 0.2

    public init(userScripts: [UserScript] = []) {
        self.userScripts = Dictionary(uniqueKeysWithValues: userScripts.map { ($0.transformID, $0) })
    }

    public func updateUserScripts(_ scripts: [UserScript]) {
        userScripts = Dictionary(uniqueKeysWithValues: scripts.map { ($0.transformID, $0) })
    }

    /// THE concealed guard + the plain-text-only rebuild. Returns the ORIGINAL request untouched
    /// (same formats, same concealed flag, same markers) when:
    ///   - the request is concealed (a credential is NEVER transformed: the done-criterion), or
    ///   - there is no plain text to transform, or
    ///   - the transform throws / aborts (fall back to the original; the missing cleanup is the
    ///     only feedback, no alert).
    /// Otherwise returns a NEW request carrying ONLY the transformed text as plain text
    /// (concealed: false, same sourceBundleID, rich/image formats dropped because they no longer
    /// match the transformed bytes).
    public func transformedPaste(_ request: PasteRequest, transform: Transform) async -> PasteRequest {
        guard !request.concealed, let plain = request.plainText else { return request }
        guard let output = try? await apply(transform, to: plain) else { return request }
        return PasteRequest(
            formats: [PasteRequest.Format(uti: PasteboardUTI.utf8PlainText, data: Data(output.utf8))],
            plainText: output,
            concealed: false,
            sourceBundleID: request.sourceBundleID
        )
    }

    /// Apply one transform to one string. Built-in → the pure function (no JSContext). User
    /// script → the sandboxed context below. Throws EngineError on a JS abort/throw/non-string.
    public func apply(_ transform: Transform, to input: String) async throws -> String {
        switch transform {
        case .builtin(let builtin):
            return try builtin.apply(input)
        case .userScript(let script):
            return try runSandboxed(source: script.source, input: input)
        }
    }

    // MARK: - The JS sandbox

    /// Run `source` (which must define `function transform(input) { ... }`) over `input` in a
    /// FRESH JSContext with NO host objects added. The defense against require/fetch/process/fs/
    /// network is that a bare JavaScriptCore context HAS none of those globals and we add none;
    /// only `input` (a string) goes in and only a string comes out. The watchdog
    /// (JSContextGroupSetExecutionTimeLimit) aborts a runaway after scriptTimeLimit.
    private func runSandboxed(source: String, input: String) throws -> String {
        #if canImport(JavaScriptCore)
        // Build the context from a fresh group via the C-API so the time-limit watchdog applies;
        // the plain JSContext() initializer gives no group handle to arm.
        let group = JSContextGroupCreate()
        defer { JSContextGroupRelease(group) }
        guard let globalRef = JSGlobalContextCreateInGroup(group, nil) else { throw EngineError.aborted }
        defer { JSGlobalContextRelease(globalRef) }

        // The watchdog: return true from the callback to terminate a script that has run past the
        // limit. No host state is captured; the callback is a stateless "yes, abort".
        JSContextGroupSetExecutionTimeLimit(group, Self.scriptTimeLimit, { _, _ in true }, nil)

        let context = JSContext(jsGlobalContextRef: globalRef)!
        // Surface a JS exception as a Swift throw rather than a silent nil; capture only the
        // message (a string), never any host object.
        var thrown: String?
        context.exceptionHandler = { _, exception in thrown = exception?.toString() }

        context.evaluateScript(source)
        if let thrown { throw EngineError.scriptThrew(thrown) }

        guard let fn = context.objectForKeyedSubscript("transform"),
              !fn.isUndefined else { throw EngineError.scriptThrew("no transform(input) function") }
        let result = fn.call(withArguments: [input])
        // A watchdog abort surfaces as an exception too; check the handler first.
        if let thrown { throw EngineError.scriptThrew(thrown) }
        guard let result, result.isString, let string = result.toString() else {
            throw EngineError.notAString
        }
        return string
        #else
        throw EngineError.aborted   // no JavaScriptCore (non-Apple platforms); built-ins still work
        #endif
    }
}
```

Notes the implementer should not re-litigate (the watchdog and the sandbox are the load-bearing,
review-this-hard parts):

- **The C-API construction is mandatory.** `JSContextGroupSetExecutionTimeLimit` takes a
  `JSContextGroupRef`; the plain `JSContext()` Swift initializer hides its group, so there is no
  handle to arm the watchdog on. The sanctioned path is `JSContextGroupCreate()` →
  `JSGlobalContextCreateInGroup(group, nil)` → `JSContext(jsGlobalContextRef:)`, with the limit set
  on the group BEFORE evaluation. Release the global context and the group in `defer` (own them; do
  not leak). The callback returns `true` to abort (the `JSShouldTerminateCallback` contract).
- **"Sandbox = add nothing" is the whole defense.** JavaScriptCore is not Node and not a browser:
  a fresh context has no `require`, `module`, `process`, `fetch`, `XMLHttpRequest`, `setTimeout`
  that outlives the call, `Function`-to-filesystem, or network. We expose only the input string as
  a call argument (not even as a global), and read back only a validated string. There is nothing
  to lock down because nothing dangerous was ever added. The tests prove the negatives
  (`typeof fetch === "undefined"`, etc.).
- **Output validation.** `result.isString` before `toString()`: a script returning an object,
  function, or number is rejected (`notAString`), and the caller falls back to the original. This
  is the "validate the output is a string" half of the sandbox.
- **The engine is an actor, run off-main.** `transformedPaste`/`apply` are `async`; the AppDelegate
  awaits them inside its paste `Task`. A `while(true)` script blocks only the engine's executor for
  ~200 ms, then throws; the main actor and the UI are never blocked. A transform is never
  `@MainActor`.
- **No content logging.** The only string captured from JS is the exception message (for the
  thrown-error case), and even that is not logged; it surfaces as a Swift error the caller swallows
  into the original-paste fallback. No `os_log`/`print` of input or output anywhere in this file.

### Step 3: `TransformStore.swift` (the persisted config + the source-app rules)

`Sources/CopyNestCore/Storage/TransformStore.swift`, mirroring `SettingsStore` (infra-01).

```swift
import Foundation

/// The persisted transforms document (the ux #12 manager's state): the user's scripts and the
/// per-source-app auto-apply rules. Separate from AppSettings because it is a list-shaped,
/// manager-edited document, not a flat toggle; a corrupt blob degrades to empty without touching
/// the rest of settings.
public struct TransformConfig: Codable, Hashable, Sendable {
    /// User-authored JS scripts. Each starts `enabled == false` on import (§4); only enabled
    /// scripts appear in the menu / are eligible for a rule.
    public var userScripts: [UserScript]
    /// Auto-apply rules keyed by the captured `sourceBundleID` (the SAME field never-capture and
    /// OCR match on). On paste, a matching, non-concealed row auto-applies the mapped transform.
    public var rulesByBundleID: [String: TransformID]

    public init(userScripts: [UserScript] = [], rulesByBundleID: [String: TransformID] = [:]) {
        self.userScripts = userScripts
        self.rulesByBundleID = rulesByBundleID
    }

    public static let empty = TransformConfig()

    /// The transforms the menu offers: every built-in, then every ENABLED user script. A disabled
    /// or absent user script is never offered and never auto-applied.
    public func availableTransforms() -> [Transform] {
        BuiltinTransform.allCases.map(Transform.builtin) +
        userScripts.filter(\.enabled).map(Transform.userScript)
    }

    /// The transform a row's source app auto-applies, if any AND if it resolves to an available
    /// (built-in or enabled-script) transform. A rule pointing at a disabled/deleted script
    /// resolves to nil (no surprise: a script the user turned off cannot fire).
    public func autoTransform(forBundleID bundleID: String?) -> Transform? {
        guard let bundleID, let id = rulesByBundleID[bundleID] else { return nil }
        return availableTransforms().first { $0.id == id }
    }
}

/// JSON-encodes `TransformConfig` to UserDefaults, degrading to `.empty` on missing or corrupt
/// data. Key suffixed `.v1` for a future schema bump, exactly like SettingsStore.
public struct TransformStore {
    private let defaults: UserDefaults
    private let key = "ai.copynest.transforms.v1"

    public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func load() -> TransformConfig {
        guard let data = defaults.data(forKey: key),
              let config = try? JSONDecoder().decode(TransformConfig.self, from: data)
        else { return .empty }
        return config
    }

    public func save(_ config: TransformConfig) {
        guard let data = try? JSONEncoder().encode(config) else { return }
        defaults.set(data, forKey: key)
    }
}
```

Notes: the rule resolution deliberately re-checks availability, so a rule whose target script was
disabled or deleted silently stops firing (it never resurrects a script the user turned off, and it
never crashes on a dangling id). The default is `.empty`: no rules, no scripts, all built-ins
available; JS never runs until a user adds AND enables a script AND picks it or wires a rule.

### Step 4: the paste-path wiring (AppDelegate)

`Sources/CopyNestApp/AppDelegate.swift`. Build the engine and load the config in `bootstrap`
(alongside the existing store/query/settings construction):

```swift
private var transformEngine: TransformEngine?
private var transformConfig: TransformConfig = .empty
private let transformStore = TransformStore()

// in bootstrap(), after settings load:
transformConfig = transformStore.load()
transformEngine = TransformEngine(userScripts: transformConfig.userScripts)
```

`paste(rowID:asPlainText:)` gains a `transform: TransformID?` parameter (nil = today's plain
paste). The diff is small and surgical: resolve the transform, guard concealed, run the engine,
write the result.

```swift
/// Decrypt a row and paste it. `transform` is non-nil for an explicit "Paste with transform"
/// pick; when nil, a source-app rule may still apply (decision 5). The transform NEVER runs on a
/// concealed request (the credential's original plaintext pastes, ConcealedType intact) and
/// produces plain-text-only output; the stored clip is never touched (history keeps the original).
private func paste(rowID: UUID, asPlainText: Bool, transform: TransformID? = nil) {
    guard let query = historyQuery, let pasteCoordinator else { return }
    let autoPaste = settings.autoPasteEnabled
    let config = transformConfig
    let engine = transformEngine
    Task { [weak self] in
        guard let request = try? await query.pasteRequest(for: rowID) else {
            await self?.refreshPanelIfNeeded()       // TTL-boundary feedback (fix-03), unchanged
            return
        }
        // Resolve which transform to run: the explicit pick wins; else a source-app rule; else
        // none. The concealed guard is BOTH here (don't even resolve a transform for a secret)
        // and inside transformedPaste (defense in depth).
        var toWrite = request
        if !request.concealed, let engine {
            let picked: Transform? = transform.flatMap { id in
                config.availableTransforms().first { $0.id == id }
            } ?? config.autoTransform(forBundleID: request.sourceBundleID)
            if let picked {
                toWrite = await engine.transformedPaste(request, transform: picked)
            }
        }
        let result = await pasteCoordinator.paste(
            toWrite,
            // A transformed paste is already plain-text-only; ⌥↩ on a non-transformed paste still
            // forces plain text. Either way the request carries the right bytes.
            mode: asPlainText ? .plainTextOnly : .fullFormats,
            autoPasteEnabled: autoPaste
        )
        guard let self else { return }
        self.panelVM?.notePasteResult(result)
        if result == .notPermitted { self.promptForAccessibilityOnce() }
        else { self.panel?.hide() }
    }
}
```

The VM construction in `openPanel()` widens the `onPaste` closure to carry the transform id, and
passes the available transforms:

```swift
onPaste: { [weak self] id, asPlainText, transform in
    self?.paste(rowID: id, asPlainText: asPlainText, transform: transform)
},
// after onDelete/onCopy/onSetTTL:
availableTransforms: transformConfig.availableTransforms(),
```

(`copy(rowID:)` is unchanged: ui-07's copy-without-pasting does NOT transform; it places the row's
real content; transforming a copy is not a v1 surface and the mock's copy is the raw clip.)

### Step 5: the VM (`pasteWithTransform`, the widened seam, the dispatch)

`Sources/CopyNestUI/Panel/HistoryPanelViewModel.swift`. The `onPaste` type widens to carry the
transform; every existing call site passes `nil`.

```swift
/// Asks the app to paste a row by id, optionally through a named transform (feature-06). Args:
/// row id, plain-text-only, and the transform to apply (nil = plain paste or a source-app rule
/// decided app-side). No-op default for tests.
private let onPaste: (UUID, Bool, TransformID?) -> Void

/// The transforms the row menu offers (built-ins + enabled user scripts), handed in by the app
/// from the TransformStore. Published so a future live-reload of the transforms manager updates
/// the menu; static for the session today.
@Published public private(set) var availableTransforms: [Transform] = []

/// The most-recently-applied transform this session, for the ⌥⌘↩ "paste with last transform"
/// hotkey. In-memory only (no persisted "last transform" in v1; see Non-goals). Cleared by the
/// lock wipe like any session state.
public private(set) var lastTransformID: TransformID?
```

`requestPaste` widens to thread the transform; `pasteWithTransform` is the menu/hotkey entry:

```swift
/// THE paste chokepoint, now transform-aware. The credential gate (deliverGated) runs FIRST and
/// unchanged: a secret-shaped row with the gate on still authenticates before onPaste fires. The
/// transform id rides through to the app, which decides (concealed-guarded) whether to apply it.
private func requestPaste(id: UUID, asPlainText: Bool, transform: TransformID? = nil) {
    deliverGated(id: id, reason: "paste a stored credential") { [weak self] in
        self?.onPaste(id, asPlainText, transform)
    }
}

/// "Paste with transform" (the ui-07 menu entry + ⌥⌘↩). Records the pick as the session's last
/// transform (for ⌥⌘↩), then funnels through the same gated path as a plain paste. A concealed
/// row never reaches a transform app-side, but it ALSO never offers this entry in the menu, so a
/// credential cannot be transformed two ways over.
public func pasteWithTransform(rowID: UUID, transform: TransformID) {
    lastTransformID = transform
    requestPaste(id: rowID, asPlainText: false, transform: transform)
}
```

`pasteSelected` grows a defaulted transform param so the ⌥⌘↩ key can pass `lastTransformID`:

```swift
public func pasteSelected(asPlainText: Bool, transform: TransformID? = nil) {
    guard let id = selectedID else { return }
    requestPaste(id: id, asPlainText: asPlainText, transform: transform)
}
```

`performMenuAction` gains the case:

```swift
case .pasteWithTransform(let id): pasteWithTransform(rowID: rowID, transform: id)
```

The init grows one defaulted param (`availableTransforms: [Transform] = []`) after `urlOpener:`,
assigned to the published property; `wipeInMemoryPlaintext()` adds `lastTransformID = nil` (session
state, dropped on lock like the rest).

### Step 6: the menu entry (`RowMenuModel`) + the ⌥⌘↩ hotkey (`HistoryPanelView`)

**`RowMenuModel.swift`:** the action enum gains a case, and `sections` gains the submenu, hidden for
secret-shaped rows. The signature widens to take the available transforms.

```swift
enum RowMenuAction: Equatable {
    case paste
    case pastePlainText
    case copyWithoutPasting
    case togglePin
    case setTTL(RowMenuTTL)
    case pasteWithTransform(TransformID)   // feature-06
    case openURL
    case neverCaptureFromApp
    case showDetails
    case delete
}

// signature widened; the app passes viewModel.availableTransforms:
static func sections(for row: HistoryRow, isLocked: Bool, transforms: [Transform]) -> [[RowMenuEntry]] {
    guard !isLocked else { return [] }
    // ... the existing paste / pin+ttl sections unchanged ...

    // "Paste with transform" submenu: a credential cannot be transformed (the done-criterion),
    // so it is offered ONLY for non-secret rows, and only when at least one transform exists.
    if !isSecretShaped(row), !transforms.isEmpty {
        sections.append([
            RowMenuEntry(id: "transform", title: "Paste with transform", systemImage: "wand.and.stars",
                         keyHint: .optionCommandReturn,      // ⌥⌘↩ (the "last transform" hotkey)
                         submenu: transforms.map { t in
                             RowMenuEntry(id: "transform-\(t.id.rawValue)", title: t.displayTitle,
                                          systemImage: "wand.and.stars",
                                          action: .pasteWithTransform(t.id))
                         })
        ])
    }
    // ... open-url / never-capture+details / delete sections unchanged ...
}
```

Add `case optionCommandReturn` to `RowMenuEntry.KeyHint` (⌥⌘↩), mapped by both renderers
(`RowContextMenuContent` → `.keyboardShortcut(.return, modifiers: [.option, .command])`;
`RowMenuPresenter` → `keyEquivalent = "\r"`, `keyEquivalentModifierMask = [.option, .command]`). The
hint sits on the submenu PARENT (the ⌥⌘↩ hotkey applies the last transform, which the submenu
header represents); the children carry no hint.

**`HistoryPanelView.swift`:** the `.contextMenu` and `presentActionMenu` pass the available
transforms; a new ⌥⌘↩ branch in the key monitor pastes with the last transform.

```swift
// in installKeyMonitor, in the unlocked section, BEFORE the bare Return handler so ⌥⌘↩ is not
// read as a plain ⌥↩ plain-text paste:
if event.keyCode == 36, flags.contains(.command), flags.contains(.option) {
    MainActor.assumeIsolated {
        guard let last = viewModel.lastTransformID else { return }   // no last transform: no-op
        viewModel.pasteSelected(asPlainText: false, transform: last)
    }
    return nil
}
```

(The existing `keyCode == 36` Return handler stays below this and keeps handling ↩ and plain ⌥↩.)
The `.contextMenu` becomes
`RowContextMenuContent(row: row, viewModel: viewModel)` with the content view reading
`viewModel.availableTransforms` internally, and `presentActionMenu` passes
`transforms: viewModel.availableTransforms` into `RowMenuModel.sections`.

### Step 7: the transforms manager UI (deferred to a thin v1)

ux #12 shows a full "Transforms" window (New / Import / per-script enable / the Claude rule). v1
ships the ENGINE + the row-menu entry + the ⌥⌘↩ hotkey + the persisted store; the **manager window
itself is deferred** to its own UI plan (it needs `New transform…` / `Import…` editors,
per-script enable toggles, and a rule editor, a real settings surface, not part of the engine).
With no manager yet, the user-script and rule data is reachable only by editing the persisted JSON
(developer-seeded for testing), and the default is empty, so the shipped behavior is: the eight
built-ins are pickable from the row menu and the preview-pane button (when that lands), and no JS
runs. State this explicitly in the doc sync so the surface is "engine + built-ins shipped, manager
UI + user-script authoring pending". (The `feature-06` light plan's step 3 "transform store with
per-source-app rules" is satisfied by the store + the rule-resolution path; the editing UI is the
follow-up.)

### Step 8: doc sync

- `docs/feature-implementation.md`: §2.D "Paste transform (JavaScriptCore + built-ins)" Planned →
  **Shipped (partial: engine + built-ins + row-menu entry + ⌥⌘↩; manager UI pending)**; §8 to past
  tense for the engine, noting the concealed-skip invariant, the plain-text-only output, and the
  deferred manager window; the §4 2.5.2 row stays as the rationale (it already describes exactly
  this design).
- `docs/ui-design.md` §13: PLANNED → **SHIPPED (partial)**; keep the mock, add the wired-vs-pending
  note (engine + built-ins + the row-menu "Paste with transform" + ⌥⌘↩ shipped; the `Transform ▾`
  pane button, the inline row wand, and the manager window pending).
- `docs/plan/PROGRESS.md`: mark feature-06 done* with the key-decisions block (the engine/model
  shape, the real watchdog, the concealed-skip invariant + its two guard sites, the store/rules
  shape, the plain-text-only transformed paste, the menu entry, JS-disabled-by-default, and the
  deferred manager UI), and the suite-count line.

## Security invariants

- **Concealed is NEVER transformed (the invariant that maps to a done-criterion).** A
  `PasteRequest` with `concealed == true` bypasses the engine entirely; `transformedPaste` returns
  the original request unchanged (same formats, ConcealedType intact), and the AppDelegate caller
  also guards `!request.concealed` before resolving any transform. The row menu additionally hides
  "Paste with transform" for secret-shaped rows. Three layers; the engine-entry guard is the
  primary, and the test asserts the returned bytes are the ORIGINAL.
- **Transform output never persists.** The stored clip is the original ciphertext; the transform
  runs on the decrypted copy at paste time only, in memory, and produces a transient `PasteRequest`
  that is written to the (local) pasteboard and dropped. No store write, no new payload row, no
  cleartext column. History always holds the original (the light-plan done-criterion).
- **The sandbox adds no host objects.** A user script runs in a fresh `JSContext` with no
  `require` / `module` / `process` / `fetch` / `XMLHttpRequest` / persistent timers / filesystem /
  network, because JavaScriptCore ships none and the engine adds none. Only the input string goes
  in (as a call argument), only a validated string comes out. No shell-out (the App Sandbox forbids
  it). The tests prove the negatives.
- **The watchdog really interrupts.** The context is built from a `JSContextGroupRef` so
  `JSContextGroupSetExecutionTimeLimit(group, 0.2, { true }, nil)` arms a real abort; a
  `while(true)` script throws within the budget rather than hanging. The engine is an actor off the
  main actor, so even the ~200 ms before the abort never blocks the UI. Proven by a REAL JSContext
  test (not a fake), so the watchdog is actually exercised.
- **User scripts are disabled by default.** `UserScript.enabled` starts false on import; only
  enabled scripts are `available` (menu, rule eligibility). The default `TransformConfig` is empty,
  so no JS runs until a user adds, enables, and picks (or rules) a script. A rule pointing at a
  disabled/deleted script resolves to nil and never fires.
- **Output is plain-text-only, never logged.** A transformed write carries only the transformed
  text as `public.utf8-plain-text` (rich/image formats dropped, since they no longer match the
  bytes), `concealed: false`. No transform input or output is logged anywhere; the only JS string
  captured is an exception message, swallowed into the original-paste fallback.
- **No new entitlement, nothing leaves the device.** `JavaScriptCore` is an in-process system
  framework (`com.apple.security.cs.allow-jit` is optional and unused; the interpreter is fine for
  short transforms). The transform reads in-memory plaintext, writes the local pasteboard, and
  persists/transmits nothing. The credential gate (`deliverGated`) is untouched and still runs
  before any secret paste.

## Non-goals

- **No transform chaining in v1.** One transform per paste (a manual pick or a matched rule), never
  a pipeline. A chain is its own data model + UI; revisit with demand.
- **No remote or downloaded scripts, ever.** Not in v1, not later. Scripts are user-authored local
  text shown in the manager. This is the §4 2.5.2 security position, non-negotiable; a "fetch a
  transform from a URL" feature would reopen the exact guideline risk this design defuses.
- **No transforms manager window in v1** (New / Import / per-script enable / rule editor). The
  engine, the built-ins, the store, the row-menu entry, and the ⌥⌘↩ hotkey ship; the authoring UI
  is a follow-up UI plan. Until it lands, user scripts and rules are reachable only via the
  persisted JSON (developer-seeded), and the default is empty.
- **No `Transform ▾` preview-pane button and no inline row wand** (ux #12 triggers). The row-menu
  entry and ⌥⌘↩ are the v1 triggers; the pane button and the wand are their own UI surface.
- **No persisted "last transform".** `lastTransformID` is session-only (cleared on lock); ⌥⌘↩
  no-ops after a relaunch until the user picks a transform again.
- **Copy-without-pasting does not transform.** ui-07's copy places the row's real content; a
  transformed copy is not a v1 surface (the mock's copy is the raw clip).
- **No em-dash / typographic normalization beyond curly→straight quotes.** Dash and ellipsis
  transforms are their own opt-in built-ins if requested.
- **Byte-level zeroization of the transformed string** is not promised (same accepted residual as
  the rest of the app: "in-memory only" means unreferenced after the paste, not scrubbed pages).

## Test plan

XCTest, zero sleeps, deterministic. The Core engine tests run a REAL `JSContext` (the watchdog and
the sandbox cannot be proven by a fake), but use no clock injection: a `while(true)` abort is timed
by the framework's own watchdog, asserted by OUTCOME (it returns/throws, the process does not hang),
not by a sleep. The VM tests reuse the ui-07 `RowMenuActionTests` harness (`makeVM`, `FakeAuthGate`,
the `onPaste` recorder) extended to record the transform id.

### `TransformBuiltinTests.swift` (new, Core, 14 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testTrimCollapsesInternalRunsKeepsLineBreaks` | `"const  x  =  run();\n    return x"` → `"const x = run();\nreturn x"` (the ux #12 headline; per-line trim drops line 2's leading run too, so no leading space survives — `split(omittingEmptySubsequences:)` is correct, plan draft was wrong) |
| 2 | `testTrimIsNoOpOnAlreadyClean` | clean text unchanged |
| 3 | `testStripRichTextIsIdentityOnString` | the string is returned verbatim (the rich-format drop is the write's job) |
| 4 | `testStraightQuotesMapsAllFourCurly` | `“…”` → `"…"`, `‘…’` → `'…'`; dashes untouched |
| 5 | `testJSONPrettyReformatsAndSortsKeys` | `{"b":1,"a":2}` → indented, keys sorted (deterministic) |
| 6 | `testJSONMinifyCompacts` | pretty input → no-whitespace output |
| 7 | `testJSONPrettyThrowsOnInvalid` | `"{not json"` throws `badInput` |
| 8 | `testBase64EncodeRoundTrips` | encode then decode returns the original |
| 9 | `testBase64DecodeThrowsOnNonBase64` | `"!!!"` throws |
| 10 | `testBase64DecodeThrowsOnNonUTF8` | valid base64 of non-UTF-8 bytes throws (no garbage string) |
| 11 | `testURLDecodeDecodesPercentEscapes` | `"a%20b%2Bc"` → `"a b+c"` |
| 12 | `testURLDecodeThrowsOnMalformed` | a dangling `%` throws |
| 13 | `testEveryBuiltinHasIDAndTitle` | `BuiltinTransform.allCases` all have a non-empty title and a `builtin.`-prefixed id (locks the menu set) |
| 14 | `testBuiltinApplyNeverConstructsJSContext` | (structural / review-noted: the built-in path has no JavaScriptCore import reachable; asserted by the pure functions being `static` on `BuiltinTransform`, JSContext-free, verified by code read; the unit form is cases 1-12 running with no engine) |

### `TransformEngineSandboxTests.swift` (new, Core, REAL JSContext, 8 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testUserScriptTransformsInput` | `function transform(i){return i.toUpperCase()}` over `"abc"` → `"ABC"` (the happy path actually runs JS) |
| 2 | `testRunawayScriptIsAbortedWithinBudget` | `function transform(i){ while(true){} }` THROWS (aborted) and the test completes, so the watchdog really interrupts; asserted by `XCTAssertThrowsError` returning, NOT by a timeout/sleep. THE watchdog proof |
| 3 | `testNoFetchGlobal` | a script asserting `typeof fetch === "undefined"` returns "ok" (the sandbox has no network) |
| 4 | `testNoRequireGlobal` | `typeof require === "undefined"` → "ok" |
| 5 | `testNoProcessGlobal` | `typeof process === "undefined"` → "ok" |
| 6 | `testNonStringReturnIsRejected` | `function transform(i){return {a:1}}` throws `notAString` (output validation) |
| 7 | `testMissingTransformFunctionThrows` | a script with no `transform` throws (no silent nil) |
| 8 | `testScriptExceptionSurfacesAsThrow` | `function transform(i){throw new Error("x")}` throws `scriptThrew`, message captured, not logged |

### `TransformEngineConcealedTests.swift` (new, Core, 5 cases): THE invariant

| # | Test | Locks in |
|---|---|---|
| 1 | `testConcealedRequestReturnedUntransformed` | a `concealed: true` request through ANY transform returns the SAME `PasteRequest` (assert `plainText` and `formats` are the ORIGINAL bytes; a credential is never transformed, the done-criterion) |
| 2 | `testNonConcealedRequestIsTransformedPlainTextOnly` | a non-concealed request → output text as plain text, `concealed == false`, rich/image formats DROPPED |
| 3 | `testTransformThrowFallsBackToOriginal` | a JSON transform over invalid JSON returns the original request (no alert, no partial write) |
| 4 | `testNilPlainTextReturnsOriginal` | an image-only request (no `plainText`) returns the original (nothing to transform) |
| 5 | `testTransformedRequestKeepsSourceBundleID` | the rebuilt request preserves `sourceBundleID` (attribution survives a transform) |

### `TransformStoreTests.swift` (new, Core, 5 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testRoundTripsScriptsAndRules` | save then load returns equal scripts + rules |
| 2 | `testDegradesToEmptyOnCorruptData` | garbage bytes under the key → `.empty` |
| 3 | `testImportedScriptDisabledByDefault` | a `UserScript(name:source:)` has `enabled == false`; `availableTransforms()` excludes it |
| 4 | `testRuleResolvesByBundleID` | `autoTransform(forBundleID:)` returns the mapped transform for a matching bundle, nil otherwise |
| 5 | `testRuleToDisabledScriptResolvesNil` | a rule pointing at a disabled script resolves to nil (a turned-off script can't fire) |

### `RowMenuModelTests.swift` additions (UI, 4 cases) + the ui-07 ripple

| # | Test | Locks in |
|---|---|---|
| 1 | `testPlainRowShowsTransformSubmenu` | a non-secret row with available transforms gains the "Paste with transform" submenu; children = the transform list |
| 2 | `testSecretShapedRowHidesTransformSubmenu` | a credential/redacted row has NO transform entry (the invariant at the menu layer) |
| 3 | `testNoTransformsHidesSubmenu` | an empty `transforms` list omits the entry (no dead submenu) |
| 4 | `testTransformSubmenuListsBuiltinsAndEnabledScriptsOnly` | the children are the 8 built-ins + only enabled user scripts |
| edit | `testUnbuiltEntriesAreAbsent` (ui-07, UPDATED) | drop "Paste with transform" from the hidden set; the remaining four (Add tag / Move to Secure / Edit before paste / Save to file) stay absent |

### `RowMenuActionTests.swift` additions (UI, 5 cases)

| # | Test | Locks in |
|---|---|---|
| 1 | `testPasteWithTransformRoutesToOnPasteWithID` | `.pasteWithTransform(id)` → `onPaste(rowID, false, id)` (the id rides through the seam) |
| 2 | `testPasteWithTransformRecordsLastTransform` | after the call, `vm.lastTransformID == id` (the ⌥⌘↩ memory) |
| 3 | `testPasteWithTransformSecretRowGatesFirst` | a secret-shaped row with the gate on: `onPaste` fires only after the auth prompt (the credential gate still runs before a transform paste) |
| 4 | `testPasteSelectedWithLastTransformPastesThroughIt` | seed `lastTransformID`, `pasteSelected(asPlainText:false, transform: last)` → `onPaste(_, false, last)` (the ⌥⌘↩ path) |
| 5 | `testLockWipeClearsLastTransform` | `setLocked(true)` nils `lastTransformID` (session state dropped on lock) |

Suite count: 329 → **≈370** (14 + 8 + 5 + 5 + 4 + 5 = 41 new; the ui-07 `testUnbuiltEntriesAreAbsent`
is edited, not added). The exact figure may shift a case or two during implementation; green is the
bar. Expected ripple: none in the existing paste tests (the `onPaste` widening adds a defaulted
`nil` transform; the existing `deliverGated`/paste behavior is byte-identical when transform is nil,
which the existing funnel tests prove for free); the one mechanical edit is widening the
`onPaste`-recorder spies' closure arity across the VM test harnesses.

### Verified by review / live pass, not unit test

- **`JavaScriptCore` links cleanly via SPM** on `import JavaScriptCore` (system framework,
  auto-linked on Apple platforms): `swift build` output confirms; the `#if canImport(JavaScriptCore)`
  guard keeps the engine compiling on non-Apple CI (built-ins still work, the JS path throws).
- **The C-API watchdog construction** (`JSContextGroupCreate` → `JSGlobalContextCreateInGroup` →
  `JSContext(jsGlobalContextRef:)` → `JSContextGroupSetExecutionTimeLimit`): the unit test (sandbox
  case 2) proves the abort behavior; the review confirms the group/context are released in `defer`
  (no leak) and the limit is set BEFORE evaluation.
- **The menu renders the transform submenu on both surfaces** (`.contextMenu` and the ⌘. NSMenu):
  the two renderers are thin mappings over the tested model; review checks they render the submenu
  and dispatch `.pasteWithTransform` with the row id. The ⌥⌘↩ key binding and its precedence over
  plain ⌥↩ are confirmed in the live pass.
- **User live checklist** (per the standing preference, ask before running any
  `copynest-ui-automation` pass; the user often verifies live UI themselves):
  1. Right-click a plain text row → "Paste with transform" → "Trim & collapse whitespace": a clip
     copied from a console pastes in its original shape (spaces collapsed).
  2. The same submenu is ABSENT on a credential row (a secret is never offered a transform), and a
     credential paste still prompts for Touch ID (the gate is unaffected).
  3. ⌥⌘↩ after one transform pick re-applies that transform to the selected row.
  4. History still shows the ORIGINAL (un-transformed) clip after a transformed paste.
  5. (Developer-seeded) a `while(true)` user script picked from the menu does NOT hang the app; the
     paste falls back to the original text.

## Done-criteria checklist

Restated from `feature-06-paste-transform-engine.md` "Done when", plus the steps it names:

- [ ] **A transform cleans a clip on paste; history still holds the original.**
      *Verify:* `TransformBuiltinTests` 1 (the trim case), `TransformEngineConcealedTests` 2
      (non-concealed → transformed plain-text-only) + 1 (original preserved in the request shape);
      the store write is never touched (review: `paste` builds a transient request, no store call) +
      live checks 1 and 4.
- [ ] **A runaway script is interrupted.** *Verify:* `TransformEngineSandboxTests` 2 (a real
      `while(true)` aborted within the ~200 ms budget via the C-API watchdog, asserted by the test
      completing with a throw, not a hang) + live check 5.
- [ ] **Credential items are never transformed.** *Verify:* `TransformEngineConcealedTests` 1 (the
      engine returns the ORIGINAL bytes for a concealed request), `RowMenuModelTests` 2 (the menu
      hides the entry for a secret-shaped row), and the AppDelegate `!request.concealed` guard
      (review) + live check 2.
- [ ] **Built-ins + JS engine, sandboxed.** *Verify:* `TransformBuiltinTests` (8 transforms),
      `TransformEngineSandboxTests` 3-5 (no fetch/require/process) + 6 (non-string rejected).
- [ ] **Per-source-app auto-apply rules; imported scripts disabled by default.** *Verify:*
      `TransformStoreTests` 3-5 (disabled-by-default, rule-by-bundleID, disabled-rule-nil).
- [ ] **The ui-07 menu entry is wired** (the hidden "Paste with transform" filled in). *Verify:*
      `RowMenuModelTests` 1-4 + the updated `testUnbuiltEntriesAreAbsent`; `RowMenuActionTests` 1-5
      (dispatch + the ⌥⌘↩ memory + the gate-first ordering).
- [ ] **`swift build` and `swift test` green (≈370), zero warnings.**

## Risks / open questions

1. **The watchdog is wall-clock, not cooperative.** `JSContextGroupSetExecutionTimeLimit` aborts
   after ~200 ms of execution; a script that blocks on something the runtime cannot interrupt (there
   is nothing to block on in this sandbox, no I/O is exposed) would be the only escape, and we
   expose none. Severity: low; the only compute a script can do is pure JS, which the time limit
   covers. Documented so review does not re-derive it.
2. **The plain-text-only transformed paste drops rich formats.** A user who transforms an
   RTF-bearing clip loses the RTF on that paste (the transform operated on plain text; the rich
   bytes no longer match). This is correct (you cannot half-transform), but it is a visible behavior
   change for a rich clip; flagged for the live pass. ⌥↩ (paste-as-plain) users already accept this.
3. **No manager UI in v1.** Without the authoring window, user scripts and rules are developer-seed
   only; the shipped user-facing surface is the eight built-ins via the row menu. The done-criteria
   for the ENGINE (sandbox, watchdog, concealed-skip, rules-resolution) are fully met and tested; the
   authoring UX is the explicit follow-up. Called out so the doc sync does not over-claim.
4. **`JIT` under Hardened Runtime.** Without `com.apple.security.cs.allow-jit`, JavaScriptCore falls
   back to its interpreter, fine for short string transforms (§4). If a future heavy transform
   wants JIT, adding the entitlement is a one-line `project.yml`/entitlements change; not needed now.
5. **Source-app rule vs. explicit pick precedence.** The explicit menu pick wins over a matched
   rule (decision 5). A user who has a Claude rule AND right-clicks "Paste with transform → JSON
   minify" gets JSON minify, not the rule. This is the intended "explicit beats automatic"; noted so
   it is not read as a bug.
6. **The `onPaste` arity widening touches every VM test harness.** Mechanical: the recorder spies'
   closures gain a third `TransformID?` parameter. The existing behavior is byte-identical when the
   transform is nil; the only work is updating the closure signatures (caught by the compiler).
7. **A user script returning a huge string** could produce a large pasteboard write. The transform
   has no size cap in v1 (the input is already a bounded clip; a script that 10×'s it is unusual).
   If profiling or abuse shows a need, a post-transform length clamp is a small follow-up; noted,
   not built.

---
*Generated: 2026-06-13*
*Based: docs/plan/feature-06-paste-transform-engine.md, docs/plan/PROGRESS.md (infra-02 paste path + PasteRequest.concealed, feature-05 deliverGated/isSecretShaped/isLocked/wipe-list, ui-07 RowMenuModel + performMenuAction + the hidden "Paste with transform" entry + testUnbuiltEntriesAreAbsent, fix-02/fix-03 pasteRequest expiry gate + injected-clock determinism, infra-01 SettingsStore pattern), docs/feature-implementation.md §8 (paste-transform flow diagram) + §4 (guideline 2.5.2) + §3 (JavaScriptCore framework row), docs/ui-design.md §13, docs/ui/ux-design.html #12 (the Claude-rule mock + the Transforms manager + the row-menu submenu + ⌥⌘↩), CLAUDE.md §3/§6/§7, source at HEAD 1946941: Sources/CopyNestCore/Security/PasteCoordinator.swift (PasteRequest shape + concealed + writeToPasteboard), Sources/CopyNestCore/Storage/HistoryQuery.swift (pasteRequest(for:now:) + the concealed derivation), Sources/CopyNestCore/Models/Settings.swift (the field-addition + SettingsStore-mirror pattern), Sources/CopyNestApp/AppDelegate.swift (paste/copy/openPanel wiring), Sources/CopyNestUI/Panel/{HistoryPanelViewModel,HistoryPanelView,RowMenuModel}.swift (the deliverGated/onPaste seam, the key monitor, the menu model), Tests/CopyNestUITests/{RowMenuActionTests,HistoryPanelLockTests}.swift + Tests/CopyNestCoreTests/PasteCoordinatorTests.swift (harness + fake patterns); JavaScriptCore watchdog API via WebKit JSContextRef.cpp / Apple JSContextGroupCreate docs (JSContextGroupSetExecutionTimeLimit + JSGlobalContextCreateInGroup + JSContext(jsGlobalContextRef:)); format model: feature-05-lock-touchid-panic-detailed.md and ui-07-row-action-menu-detailed.md*
*Prompt: Expand the feature-06 light plan into an implementation-ready plan: a TransformEngine (Core, off-main actor) with pure-Swift built-ins (trim/collapse, strip-rich, smart→straight quotes, JSON pretty/minify, base64 enc/dec, URL decode) that never touch JavaScriptCore, plus a hard-sandboxed user-JS path in a fresh JSContext built from a JSContextGroupRef whose JSContextGroupSetExecutionTimeLimit watchdog (~200ms) aborts a runaway; the central security invariant that a concealed PasteRequest is never transformed (guarded at the engine entry AND the AppDelegate caller, with the menu hiding the entry for secret rows); a separate persisted TransformStore (TransformConfig: enabled-by-hand user scripts + per-sourceBundleID rules) mirroring SettingsStore; the paste-path wiring slotting the engine into AppDelegate.paste after the credential gate and the decrypt, producing a plain-text-only transformed PasteRequest; the ui-07 "Paste with transform" submenu + the ⌥⌘↩ last-transform hotkey; the App Store 2.5.2 framing; and a 41-case test plan (built-ins pure-correct, a REAL JSContext proving the watchdog interrupts a while(true) and the sandbox has no fetch/require, the concealed-returns-original invariant, rule-by-bundleID, menu hides for secrets) growing the suite from 329 to ≈370.*
