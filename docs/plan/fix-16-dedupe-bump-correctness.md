# Fix 16 · Dedupe correctness (bump, framing, expired rows)

**Track:** Fix  **Order:** 46  **Status:** Done (2026-07-24; insertOrBump bump dedupe, v2 framed fingerprint with amnesty, last_seen_at recency; review SHIP)  **Depends on:** fix-13 (fingerprint built in the payload loop)

## Why

2026-07-04 audit, storage findings 1, 2, 6 (crypto F7 same root). Three defects
share the dedupe design (single-row `recentHash` check + UNIQUE `content_hash` +
`INSERT OR REPLACE` as the collision backstop):

1. **Re-copying older content destroys the original row.** The dedupe check only
   compares the newest row (`ClipStore.swift:215-219`); any match deeper in history
   hits the UNIQUE constraint (`ClipStore.swift:47`) and REPLACE
   (`ClipStore.swift:113`) deletes the old row (payloads cascade, pin lost, fresh
   TTL, new UUID). A pinned license key re-copied later silently becomes an
   unpinned row; credential-shaped ones get 60s to live. The replaced row's id is
   never forwarded to `SearchIndex.remove`, so its decrypted text ghosts in the
   in-memory index until lock/wipe.
2. **Duplicate-of-expired loses the fresh copy.** `recentHash()` has no
   expiry condition and `touchLastSeen` (`ClipStore.swift:221-228`) never refreshes
   `expires_at`, so re-copying a credential after its 60s TTL takes the
   `.duplicate` path, pulses "captured", and stores nothing; the purge then deletes
   the only row.
3. **Fingerprint input is unframed.** `hashInput` concatenates raw payload bytes
   with no length/UTI delimiters (`CaptureCoordinator.swift:239`), so distinct
   multi-representation clips can MAC-collide ({"ab","c"} vs {"a","bc"}).

**Decision taken (user can veto): bump-existing-row dedupe.** On re-copy of any
live row: move it to the top, keep its identity and pin, refresh TTL. No
delete-and-reinsert.

## Steps

1. Frame the fingerprint: length-prefix each `uti || payload` pair before MACing.
   Version the fingerprint (v2) so old rows' hashes are simply never matched
   against new-format ones (no plaintext recompute needed); note this one-time
   dedupe amnesty in the doc.
   One-time dedupe amnesty: existing rows keep their v1 digest, so the first
   re-copy of pre-fix content after this fix inserts a fresh row beside the old
   one instead of bumping it; the old row ages out through its own TTL,
   eviction, or manual delete.
2. Replace the newest-row-only check with a store lookup by fingerprint over LIVE
   (unexpired or pinned) rows, inside one transaction:
   - live match → bump: update `last_seen_at`, refresh `expires_at` from the
     category TTL, keep pin/UUID/payloads; surface it as the most recent row.
   - expired unpinned match → purge that row (forward its id to the search index)
     and insert fresh.
   - no match → plain `INSERT` (drop `OR REPLACE`; a conflict now indicates a bug
     and should error, not destroy data).
3. Decide the recency sort key in the detail phase (bump `captured_at` vs sort by
   `max(captured_at, last_seen_at)`), and align capacity eviction
   (`ClipStore.swift:242` orders by `captured_at`) to the same notion so a
   frequently bumped row is not evicted as "oldest".

## Needs

- No new permissions. Data-loss fix with a crypto-adjacent edge (fingerprint
  framing under the HKDF-derived HMAC subkey, `CryptoBox.swift:32-39`).
- Test-first: pinned row survives re-copy with pin intact; credential re-copy
  after expiry stores a fresh row; framing test ({"ab","c"} vs {"a","bc"}
  fingerprints differ); REPLACE-driven row destruction is impossible (conflict
  errors); search index never ghosts a replaced id.

## Find the detail

- `Sources/CopyNestCore/Storage/ClipStore.swift:47, 113, 215-228, 242`
- `Sources/CopyNestCore/Capture/CaptureCoordinator.swift:239, 282-289, 356-358`
- `Sources/CopyNestCore/Security/CryptoBox.swift:32-39`
- `Sources/CopyNestCore/Storage/SearchIndex.swift` (remove path)

## Done when

- Re-copying any live row bumps it (pin, UUID, payloads intact, TTL refreshed);
  re-copying an expired one stores a fresh row; no path deletes a row as a side
  effect of insert; the index holds no ghost entries; all pinned by tests.
- `swift build` + `swift test` green.
