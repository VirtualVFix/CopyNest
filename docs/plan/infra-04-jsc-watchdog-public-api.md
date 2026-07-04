# Infra 04 · JSC watchdog on public API (drop CJSCPrivate)

**Track:** Infra  **Order:** 54  **Status:** Planned  **Depends on:** feature-06 (transform engine); gates infra-05

## Why

2026-07-04 audit, App Store finding 4 (likely rejection). The transform engine's
runaway-script watchdog calls `JSContextGroupSetExecutionTimeLimit`
(`TransformEngine.swift:87`), a symbol declared only in WebKit's private
`JSContextRefPrivate.h` and re-declared locally in
`Sources/CJSCPrivate/include/CJSCPrivate.h`. The symbol lands in the binary's
undefined-symbol table, which App Review's static analysis scans (Guideline
2.5.1). `docs/feature-implementation.md:234` already rates this "Moderate (2.5.1)"
and suggests Developer ID, while `docs/design.md` §7.5 says "Mac App Store only";
the contradiction has no recorded decision.

**Decision taken (user can veto): target the Mac App Store**, so the private
symbol must go.

## Steps

1. Replace the watchdog with a public-API timeout for user-authored transforms.
   Detail phase picks between:
   - run each script on a dedicated worker thread with a deadline; on timeout,
     return failure and abandon the thread (a leaked thread on a true `while(true)`
     is the accepted cost; scripts are short user transforms), or
   - cooperative interruption if JavaScriptCore's public surface at the macOS 15
     SDK offers one that actually fires mid-loop.
2. Delete the `CJSCPrivate` target from `Package.swift` and the include; verify
   `nm` shows no private WebKit symbols in the binary.
3. Keep the sandboxed-transform security posture unchanged (feature-06's
   TransformEngineSandboxTests still green; timeout behavior pinned by
   TransformEngine tests).
4. Record the distribution decision in `docs/design.md` §7.5 and fix the
   `feature-implementation.md` row so the two stop contradicting each other.

## Needs

- No entitlements change. Security note: the watchdog is a DoS guard for
  user-authored JS, not a secret path; the replacement must not weaken the
  no-JIT / sandboxed evaluation posture.
- Test-first: a `while(true)` transform times out and fails cleanly; a normal
  transform is unaffected; no `JSContextGroupSetExecutionTimeLimit` reference in
  the built product (scripted symbol check).

## Find the detail

- `Sources/CopyNestCore/Transform/TransformEngine.swift:80-100`
- `Sources/CJSCPrivate/include/CJSCPrivate.h`, `Package.swift`
- `docs/feature-implementation.md:234`, `docs/design.md` §7.5
- `Tests/CopyNestCoreTests/TransformEngineSandboxTests.swift`

## Done when

- No private API symbol in the binary (verified by the symbol check); runaway
  transforms still time out; docs carry one consistent distribution decision.
- `swift build` + `swift test` green.
