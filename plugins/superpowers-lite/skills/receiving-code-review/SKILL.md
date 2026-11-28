---
name: receiving-code-review
description: Use when review feedback arrives (a human reviewer, a PR bot, or a review subagent) and before implementing any suggestion, especially when an item is unclear or looks technically wrong. Requires verifying each item against the code, not performative agreement or blind implementation. Triggers on "address the review comments", "fix the PR feedback", pasted reviewer comments.
---

# Receiving code review

Evaluate feedback technically; do not perform agreement. Verify before implementing, ask before assuming.

## Procedure

1. **Read** all the feedback before reacting.
2. **Understand**: restate each item as a requirement, or ask.
3. **Clarify first**: if any item is unclear, stop and ask about it before implementing anything. Items interact, so partial understanding yields wrong fixes. ("I understand 1, 2, 3, 6; need clarification on 4 and 5 before proceeding.")
4. **Verify** each item against the codebase.
5. **Respond** with a technical acknowledgment or reasoned pushback.
6. **Implement** one item at a time, testing each: blocking issues (breakage, security) first, then simple fixes, then complex ones. Check for regressions at the end.

## Verify before implementing

Trust the user's own feedback after understanding it (still ask if scope is unclear). Treat external reviewers (people outside the conversation, bots, review agents) skeptically. Before applying a suggestion check that it:

- is correct for **this** codebase and stack
- doesn't break existing behavior
- doesn't override a deliberate choice (legacy or compatibility reasons)
- works on every supported platform and version
- comes from a reviewer who has the full context

If you can't verify it, say so and ask: "I can't verify this without X. Investigate, ask, or proceed?" If it conflicts with a prior decision of the user, stop and discuss.

**YAGNI check:** when a reviewer asks for a feature to be "implemented properly", grep for real usage. If nothing uses it, propose removing it instead of building it out.

## Push back when

The suggestion breaks behavior, lacks context, adds unused features, is wrong for the stack, or conflicts with an architectural decision. Use technical reasoning and specific questions, cite tests or code, and bring in the user for architectural calls.

## Tone

- No performative agreement or gratitude ("You're absolutely right!", "Great catch!", "Thanks for…"). State the fix or the requirement instead: "Fixed: <what changed>."
- If you pushed back and were wrong: "Checked X; it does Y. Fixing." No apology, no defense.

## Examples

- Reviewer: "Remove legacy code." → Don't comply. Check first: "Build target is 10.15+, this API needs 13+, so the legacy path is needed for compatibility. The bundle ID there is wrong: fix it, or drop pre-13 support?"
- Reviewer: "Add proper metrics with DB, date filters, CSV export." → "Nothing calls this endpoint. Remove it (YAGNI), or is there usage I'm missing?"

## GitHub

Reply to inline review comments inside their thread (`gh api repos/{owner}/{repo}/pulls/{pr}/comments/{id}/replies`), not as a top-level PR comment.
