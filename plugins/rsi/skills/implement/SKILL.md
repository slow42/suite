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

If the code forces a deviation from the spec, update the spec and add a Decisions row saying why. If the deviation touches approved Scope or Design, tell the user before continuing, and if it changes a decision that has an ADR, write a superseding ADR per `rsi:spec`. A deviation that needs neither still goes in the report to the user at the end of the PR (step 4), so they can check it in review.

Never edit or delete a test to make it pass unless the requirement it checks changed; if you think a test is wrong, say why in the report instead.

## 3. Coverage

Before finishing, map every requirement to the test or check that proves it. Any requirement without evidence is unfinished work.

## 4. Review, verify and finish (every code-changing track)

Run these in order for each PR, none skippable:

Several steps run a pstack skill. `<pstack>` is the pstack plugin folder (the rsi SessionStart hook names it; elsewhere it is the installed pstack plugin's root). pstack skills refuse to be invoked as skills: read `<pstack>/skills/<name>/SKILL.md` and follow it, mapping its Cursor names with `<pstack>/docs/harness/claude-code.md` in Claude Code. If pstack is not installed, skip those steps and say so in the report.

1. **Review:** invoke the built-in `code-review` skill with the PR number, or before the PR exists the branch name, as its target; never name the base branch, which reviews the wrong range. A review that names no changed file did not run: rerun it with an explicit target. Fix every real finding and re-run the affected tests. Also check the house rules in `rsi:route`: imports at top, no planning references in source comments.
   - **Blast radius:** start a fresh subagent on a different model from the one that wrote the code, give it the base ref and the branch, and tell it to read `<pstack>/skills/blast-radius/SKILL.md` and follow it. It finds what the diff breaks outside itself, especially existing flows the diff touched, and proves its safety fact by running code. Treat its confirmed risks as review findings.
2. **Verify yourself:** invoke `superpowers-lite:verification-before-completion`. Run the full relevant test suite and linters and read the output; no success claim without it.
3. **Verify independently:** an agent grading its own work passes green unit suites, weakened tests and features never run end to end. Start a fresh `change-verifier` subagent (`rsi:change-verifier` in Claude Code; elsewhere a general subagent whose first line is `Read <plugin>/agents/change-verifier.md before anything else.`). Brief it with only: the requirements (the spec's Scope section, or on the fix track the bug report and reproduction), the base ref, how the repo is run if known, and the notes path `.rsi/<slug>/notes/verify-pr<N>.md`. Never pass your summary of what you built or why it works. Tell it where `<pstack>` is.
   - **No verify skill yet:** if the change touches a runnable app with no `verify-<app>` skill, ask the user whether to build one first. If yes, a fresh subagent reads `<pstack>/skills/create-verification-skill/SKILL.md` and follows it, committing the skill on the branch; it reports suspected defects to you and keeps them out of the skill, whose recipes every later verifier follows. Treat those defects as review findings.
   - **Several features:** when the PR changes several independent features, follow `<pstack>/skills/swarm/SKILL.md` instead of starting one verifier: one `change-verifier` per feature slice, run locally, each briefed as above plus its slice of requirements and a run-id prefix of its own. A worker that dies or leaves rows UNVERIFIED for `budget` is a gap, never a pass: respawn it once, then report the gap.
   - **Clean up:** after every verifier or worker returns or dies, stop any process it started that still runs, by the PIDs in its notes or its verify skill's run folders, never by name.
   - Fix every FAIL and every test-integrity flag, or explain the flag in the report; fix beyond-spec defects the change introduced and list the rest in the report. Then run a fresh verifier again. After two failing rounds, stop and bring the notes to the user.
   - UNVERIFIED requirements go in the report. If they are unverified because the project has no scripted way to drive the app, tell the user that pstack's `/create-verification-skill` builds one.
   - On the quick track skip the subagent but still audit your own diff for test tampering as in the role file.
4. **Report** to the user, per PR: the verifier's verdict and notes path, any UNVERIFIED requirements and integrity flags you kept, and every spec deviation from step 2 with its Decisions row.
5. **Finish:** invoke `superpowers-lite:finishing-a-development-branch`. Default offer is one PR per spec PR with a dense description. Open or push only after the user says yes, and never merge unless asked.
6. If the work is done and the worktree is no longer needed, offer to remove it.
