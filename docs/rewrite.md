# Rewrite brief

## Starting point

The owner selected a new local history, a Rust core, Swift for UI and required Apple framework access, and Apache-2.0 for original rewrite work. Preserve the Swift database, keychain entries, settings and pins in place. Allocate a distinct app/container identity, storage directory and key service before any integration run. Omit sync, its settings and design placeholders, account setup, CloudKit, cross-device state, cloud entitlements and network client entitlement. The Swift implementation remains accessible at dev commit 52f7f1f. The original branch preserves GitHub main at 30c764f. The local Swift scaffold was 722ebf8.

## What the sources establish

The reference project's design section 0.5 and UI inventory describe multiple generations of work. AppDelegate constructs a Vision OCR extractor and a transform engine. SettingsView mounts LogsTab. The earlier inventory still lists some of these as planned. The cloud service throws on enable, the app already has settings for cloud sync, and its entitlements already declare cloud and outgoing network access. The earlier four-step onboarding was removed. Use call sites and exercised behavior to resolve status.

The strongest reasons to revisit the design are independent of language. Clipboard permission can change between capture and persistence. A lock transition can race a delayed preview, index rebuild or paste. Showing an unavailable key as an empty history makes recovery dangerous. SQL metadata, logs, thumbnails and partial secret previews each offer a path around payload encryption. Make these cases part of acceptance before choosing a storage crate or building the UI.

## Proposed first-use path for discussion

Launch to a menu-bar status item. The user enables capture explicitly, copies a sample from an allowed app, opens history with Option-Command-V, types to filter, and chooses a row. Copy-back works with clipboard permission alone. Delivering Command-V into the previous app is a separate, optional Accessibility action. When capture is paused, locked or denied, explain the state where the user acts. Keep previews out of the menu-bar status menu by default. Label destructive actions by their effect on pins and history.

The first decision is which features belong on this path. Candidates for a smaller first release include a single history panel, fixed secret masking, local text search, image capture, pin/delete, retention, privacy controls, and an actionable permission state. Review the trade-offs of OCR, watched folders, PII tagging, transforms, extra preview surfaces and log export before scheduling them. A deferred row stays in the inventory until the owner chooses its disposition.

## Work sequence

| Phase | Deliverable and completion check | Concurrency and dependency |
|---|---|---|
| 0. Establish baseline | Confirm refs and identity, preserve old history, rerun Swift suite, create fresh rewrite materials | Manager |
| 1. Discovery | Source-traced feature matrix, UI journeys and exclusions, storage/FFI/security options, verified Linux test lane | Four independent curators: scope, flows, trust, bench |
| 2. Decide | Resolve disagreements in the matrix, select first-release features with owner, record acceptance criteria and threat model | Manager integrates the four reviews before assigning product code |
| 3. First working slice | Real opt-in text copy through native pasteboard to Rust storage and back through the panel, including denial, lock and restart | Core contracts first. Storage, native adapters, UI and conformance fixtures then run in parallel |
| 4. Selected features | Land vertical slices against the accepted inventory. Exercise lock/expiry/cancellation through every newly exposed surface | Split by write ownership, sequence schema or ABI changes ahead of consumers |
| 5. Release verification | Test portable core offline, run native and signed host checks, inspect entitlements and licensing, document residual limits, verify separate data roots | Test catalog and packaging can overlap. Manager reviews evidence and handles release decisions |

The machine reported 10 logical CPUs and 24 GiB RAM. Docker reported 10 CPUs and about 7.75 GiB RAM. Start with four curator sessions. During test-heavy work serialize signed builds and the Docker build until memory pressure and completion times justify more. Stagger child workers when several curators reach the same review stage.
