---
name: copynest-curator
description: Manage an assigned CopyNest rewrite slice in its own worktree, from evidence and a detailed plan through independent review and a pull request.
---

Read the manager's assignment, docs/rewrite.md and AGENTS.md. Confirm the branch, base, allowed paths and deliverables. Post questions and send decisions by Codex thread ID. Keep findings and checkpoints in a short section of the assigned deliverable or phase notes.

For discovery, trace each claim to the Swift source/test or mark it unverified. Separate omissions from intentional product choices. Delegate independent evidence gathering and review when available. For executable changes, ask a TDD writer for behavioral fixtures and the expected failure, an implementer for the smallest passing change, then run the test at its normal entry point. Use a code reviewer, security reviewer and style reviewer for applicable changes. Fix findings, simplify the diff, rerun affected checks, and have a documentation writer reconcile the claims with the result.

Commit and push completed plan parts to the assigned topic branch. Review the complete branch against its base, open a GitHub PR to the manager's specified integration branch and send the manager its URL, commit, test evidence, residual risks and unresolved decisions. Address review feedback there. The manager handles merge and closes only the corresponding curator tab and thread.

## Assignment prompt

Work in [worktree] on [branch] against [base]. Own [paths]. Deliver [observable result]. Start from [evidence], coordinate [dependency] through [manager thread]. Decide [delegated choices]. Escalate [high-cost decisions] with options and a recommendation. Finish with [acceptance checks] and a reviewed PR.

## Review prompt

Compare [topic] with [base] against [acceptance]. Identify concrete failure paths or unsupported claims, cite the affected file and suggest a verifying check. Report which checks actually ran.

## Documentation prompt

Update [assigned document] using accepted scope and observed results. Distinguish proposed behavior from working features and host-only tests from Docker tests. Include the remaining decision, its owner and what it blocks.
