# Working on CopyNest

Implement the accepted scope in Rust. Keep Swift for macOS views, event delivery, permissions and native security services. The manager owns integration, cross-team decisions and user questions. Curators own isolated worktrees and the scope in their assignment. Read docs/rewrite.md and use the copynest-curator skill.

Write original Apache-2.0 material. Study behavior in the Swift reference, cite paths and commit IDs, and author new code, docs and fixtures independently. Check third-party licenses and notices before importing anything. Leave earlier GPL content under its recorded terms.

Use synthetic data and separate test namespaces. Keep clipboard bytes, previews, fingerprints, secret lengths, user file paths and keys out of logs, artifacts and messages. Permission and source checks precede payload access. Lock and pause invalidate pending operations. Surface errors accessing existing keys. Keep production builds free of diagnostic bypasses. Limit entitlement requests to agreed features. Use public OS APIs, gate APIs newer than the deployment target, and verify Apple behavior in a signed host. Confirm that secure markers travel with restored content.

Use Herdr for tab lifecycle, Codex thread messages for assignments, decisions and handoffs. Name the tab and thread alike. Record the thread ID, worktree, branch, dependencies and next action in manager notes. All questions go to the manager thread. A curator may identify a product choice and propose a default. Only the manager asks the owner via the interactive question tool.

## Model and effort map

| Role | Model | Effort | Assignment |
|---|---|---|---|
| Manager | gpt-6.2-astra | high | Product decisions, dependency order, integration and final review |
| Curator | gpt-6.2-astra | medium | Evidence, phase plan, division of work, review and PR |
| TDD writer | gpt-6.2-sol | high | Independent acceptance cases and failing regression first |
| Implementer | gpt-6.2-sol | high | Smallest correct vertical slice |
| Code reviewer | gpt-6.2-astra | high | Concurrency, cancellation and behavioral correctness |
| Security reviewer | gpt-6.2-astra | xhigh | Threat model, key lifecycle, data disclosure and FFI |
| Style and simplification | gpt-6.2-sol | medium | Readability and removal of accidental complexity |
| Documentation and verification | gpt-6.2-sol | medium | Reproducible checks and user-facing behavior |

Use available equivalents when a model is unavailable and record the actual choice. The manager assigns scarce parallel slots, so four curators can trade off implementation and review work. Do not have two workers edit the same file at once.
