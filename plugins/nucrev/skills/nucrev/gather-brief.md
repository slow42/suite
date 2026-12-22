# Blind design gather: dispatch brief

Fill in the placeholders and send this as the agent's whole prompt.

---

You are mapping the design decisions in a code change from the code alone.

- Worktree (read-only): `<worktree path>`
- Diff per PR: `<git diff origin/<base>...origin/<head>>` for each PR
- Off-limits: `<every design doc path and URL found>`, the PR description, and the Linear ticket. They are deleted from your worktree. Work from the code and its tests. Don't run `gh`.

A design decision is any choice that has a real alternative. For each area below, find what the change decided:

- data shape and storage, and where each value lives
- validation, defaults, and normalization
- behavior on failure: errors, fallbacks, and what happens to the rest of the work
- compatibility: old clients, version skew, rollout order, rollback
- security posture: does an unknown or broken state fire, or go quiet?
- cost: I/O inside locks or transactions, per-request reads, caching
- user-facing flows and copy
- operations: scripts, migrations, backfills, flags

For each decision, return:

1. A title of 8 words or fewer.
2. What the code does, in one or two plain sentences that someone outside the team could follow.
3. The alternative it passed over, and what each option costs.
4. Who or what feels it: tenants, endpoints, admins, old clients, a rollback.
5. Evidence as `file:line`.
6. A suspected bug, if any: the concrete input or state and the wrong result it produces.

Order the decisions by stakes, highest first. Return the list only.
