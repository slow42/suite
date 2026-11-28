---
name: verification-before-completion
description: Use before claiming work is complete, fixed, or passing, and before committing, pushing, or opening a PR. Requires running the verification command and reading its output before any success claim. Triggers on "done", "fixed", "tests pass", "ready", "ship it", or any urge to report success.
---

# Verification before completion

Evidence before claims. A claim about state ("tests pass", "bug fixed", "agent finished") is only allowed if the command that proves it ran in this turn and its output was read.

## Gate

Before any status claim or expression of satisfaction:

1. **Identify** the command that proves the claim.
2. **Run** it in full, fresh. Not a subset, not a cached result.
3. **Read** all output and the exit code; count failures.
4. **Compare** output to the claim. If it disagrees, report the actual state with the evidence.
5. **Claim**, quoting the evidence.

Skipping a step is guessing, not verifying. Rewording a claim ("should be fine", "looks good") does not escape the rule; the spirit applies to paraphrases and implied success.

## Claim → required evidence

| Claim | Requires | Not enough |
|---|---|---|
| Tests pass | Test run this turn, 0 failures | Earlier run, "should pass" |
| Linter clean | Linter output, 0 errors | Tests passing, partial run |
| Build succeeds | Build command, exit 0 | Linter passing, plausible logs |
| Bug fixed | Original symptom reproduced, now passes | Code changed, assumed fixed |
| Regression test works | Red-green: passes, revert fix → must fail, restore → passes | Passed once |
| Subagent finished | VCS diff shows the changes | Subagent's own success report |
| Requirements met | Line-by-line checklist against the spec or plan | Tests passing |

## Stop signs

- "should", "probably", "seems to", "I'm confident"
- "Great!", "Done!", "Perfect!" before running anything
- About to commit, push, or open a PR without a fresh run
- Trusting a subagent's report; partial checks; "just this once"; being tired of the task

Run the check instead.

## Apply before

Any success or completion statement, commit, PR, moving to the next task, and handing work to another agent.
