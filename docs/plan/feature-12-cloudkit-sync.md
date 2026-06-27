# Feature 12 · CloudKit E2EE sync

**Track:** Feature  **Order:** 12  **Status:** Blocked (provisioning: needs a real DEVELOPMENT_TEAM + CloudKit container; see PROGRESS.md)  **Depends on:** provisioning (DEVELOPMENT_TEAM + container)

## Goal

Sync history end-to-end-encrypted across the user's Macs. `CloudSyncService` is a
no-op today; the Sync tab flips flags that move no data.

## Steps

1. Provision: set `DEVELOPMENT_TEAM` in `project.yml`, create the CloudKit private
   container, author the schema in the CloudKit Dashboard.
2. Client-side E2EE wrap (Argon2id-derived key) before upload; CloudKit sees
   ciphertext + minimal metadata only.
3. Device pairing (passphrase or short-PIN + CKShare handshake).
4. Selective per-category sync and per-device receive-only mode.
5. Conflict resolution: last-write-wins on payload, union on tags + pin.

## Needs

The four forward-declared entitlements: `network.client`, `icloud-services`
(CloudKit), `icloud-container-identifiers`, `application-groups`. Already in
`CopyNest.entitlements`.

## Find the detail

- `docs/feature-implementation.md` §11 (CloudKit E2EE sync), §3 entitlements
- `docs/design.md` §6.2, §7.3, §8, §10 (build order step 8)
- code: `Sync/CloudSyncService.swift` (`DisabledCloudSyncService` today)

## Logging (feature-16)

- Log the sync lifecycle through the `AppLog` shim as metadata-only `sync` lines
  (`.info` / `.error`): e.g. `Sync: pushed N records`, `Sync: pulled N records`,
  `Sync: paused`, and failures recorded BY TYPE only (`Sync failed: network` /
  `quota` / `auth`), never an error string that could echo data.
- CRITICAL: sync is zero-knowledge E2EE, so a log line may carry ONLY counts and
  status. Never log plaintext, never ciphertext, never a record payload, never the
  derived key. The metadata-only invariant feature-16 enforces for capture lines
  applies here too, and it is a release blocker.

## Done when

- Two Macs converge on the same history within seconds.
- A wipe on one device propagates; CloudKit holds only ciphertext.
