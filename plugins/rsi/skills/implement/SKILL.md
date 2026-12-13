---
name: implement
description: Build an approved spec PR by PR, task by task, with tests, review, verification, and a clean finish. Use after spec on the feature track, when the user says "implement this" or "start building", and for the verify-and-finish phase of every code-changing track.
---

# Implement

Input: slug. Work from inside the task's worktree.

## 1. Load

Read `.rsi/<slug>/spec.md`. Register each task in the agent's task tracker if it has one; do not write a tasks file. Stop if Scope or Design is not `approved`.

## 2. Execute, one PR at a time

Follow the spec's PR structure in order: one branch per PR, stacked on the previous PR's branch when the spec says so (the worktree's branch is the first). Finish and verify a PR before starting the next.

Pick an execution mode and tell the user which:

- **Subagent per task** (default when subagents exist): a fresh subagent per task, then a review of spec compliance followed by code quality before the next task.
- **Parallel**: independent tasks concurrently, dependent ones after.
- **Inline**: tasks in this session with a checkpoint after each.

Every task is test-first: invoke `mattpocock-skills:tdd` (failing test, minimal code, passing test, refactor), then commit.

If the code forces a deviation from the spec, update the spec and add a Decisions row saying why. If the deviation touches approved Scope or Design, tell the user before continuing, and if it changes a decision that has an ADR, write a superseding ADR per `rsi:spec`.

## 3. Coverage

Before finishing, map every requirement to the test or check that proves it. Any requirement without evidence is unfinished work.

## 4. Review, verify and finish (every code-changing track)

Run these in order for each PR, none skippable:

1. **Review:** invoke the built-in `code-review` skill on the PR's diff against its base. Fix every real finding and re-run the affected tests. Also check the house rules in `rsi:route`: imports at top, no planning references in source comments.
2. **Verify:** invoke `superpowers-lite:verification-before-completion`. Run the full relevant test suite and linters and read the output; no success claim without it.
3. **Finish:** invoke `superpowers-lite:finishing-a-development-branch`. Default offer is one PR per spec PR with a dense description. Open or push only after the user says yes, and never merge unless asked.
4. If the work is done and the worktree is no longer needed, offer to remove it.
