---
name: nucrev
description: Use when reviewing someone else's pull request or PR stack and the reviewer wants every design decision in the code laid out plainly for a ruling, the drift from the original design doc, and the bugs, posted as inline comments plus one summary on GitHub and Slack. Triggers include "nucrev", "nucliAIR CR", "CR this PR with design decisions", "review the design choices in PR N", or a request to combine code-review and thermonuclear reviews.
argument-hint: "<PR number | URL | list of stacked PRs>"
---

# nucrev

A pull request review that shows the reviewer each design decision the code makes, gets a ruling on every one of them, and then posts the bugs inline and one plain-language summary to GitHub and Slack.

## 1. Scope the target

For each PR: `gh pr view <n> --json number,title,body,headRefName,headRefOid,baseRefName,mergeable`. In a stack, each PR's own diff is `git diff origin/<base>...origin/<head>`. Check out each head in a read-only worktree. Note stack hygiene for the summary: a CONFLICTING PR has no CI on its head, and a base that lags main needs a restack.

## 2. Ask which passes to run

Ask this before any review work, as one multi-select AskUserQuestion:

- **Design scraping and rulings** (section 3)
- **Code review** (section 4)
- **Thermonuclear code-quality review** (section 5)

Run only the passes the reviewer picks.

## 3. Design scraping and rulings

1. **Find the design doc.** Look for links in the PR body, design or spec docs that the diff adds, and the linked Linear ticket. When none exists, skip step 3 of this list without mentioning it.
2. **Gather blind.** Dispatch one agent with `gather-brief.md`. Before you dispatch it, delete every design doc found in step 1 from its scratch worktree, and put each doc path and URL in the brief's off-limits list. It reads only the code, so the decisions it returns come from what the code does, including logic the doc never intended.
3. **Compare with the doc.** Dispatch a separate agent with `deviation-brief.md`.
4. **Build the decision table.** Merge both results. Each row holds an id, the decision in plain words, what it costs, file:line evidence, a tag (matches doc / differs from doc / not in doc), a suspected-bug flag, and an empty **ruling** slot. Before you present them, read the code behind every "differs" row and every suspected bug yourself.
5. **Get rulings.** The table is done when every ruling slot is filled, including rows that look fine. Ask with AskUserQuestion, four questions per call, the highest-stakes rows first, until no slot is empty. Write each question so it stands alone, because the reviewer may see only the dialog, and follow the plain-language rules in `output-format.md`. It says:
   - what the code does and what that costs for an admin, tenant, endpoint or rollout
   - `(CHANGED FROM DESIGN DOC)` when the row differs from the doc
   - the options: **Accept**, **Accept, note for the author**, **Change to** a concrete alternative

   When the reviewer asks for an explanation, answer in plain text with a concrete example. Then ask that row again.

## 4. Code review

Run the built-in `code-review` skill once per PR, with the PR number as its target and without `--comment` or `--fix`: findings come back here, and section 8 posts them. Also check two things it does not cover: errors swallowed by catch blocks or silent fallbacks, and whether the tests exercise the changed behavior. Try to break each claim in the PR description.

For AirSecurity/marketplace, also apply `air-skills:air-review-focus`.

## 5. Thermonuclear

Dispatch one agent. Its brief is the text of `thermonuclear.md`, the diff commands, and the instruction to report findings without editing anything.

## 6. Verify

Before a finding goes into a draft, open the code it cites:
- **Confirmed:** it goes in.
- **Not reproducible:** drop it, or list it in the summary marked "reviewer finding, not verified". It never goes inline.

Fetch the PR heads again. When a head has moved, re-check each finding at the new head.

## 7. Compose

Follow `output-format.md`. Inline comments carry bugs and code fixes only. The summary's three sections come from the rulings and the verified findings.

## 8. Show the drafts, then post

Show the full drafts. Post only after the reviewer approves them in this run.

- **Inline:** one review per PR, `gh api repos/<o>/<r>/pulls/<n>/reviews` with `event: COMMENT` and `commit_id` set to the head SHA. Anchor each comment to a line in that PR's own diff (`side: RIGHT`).
- **Summary:** an issue comment on the first PR of the stack.
- **Slack:** search for the message that posted the PR URL and tagged the reviewer, and reply in its thread. When none is found, ask the reviewer where to post.

Posts go out under the reviewer's name with no AI attribution.

## Common mistakes

| Mistake | Fix |
|---|---|
| Reading the design doc before gathering decisions | The blind agent runs first, with the docs deleted from its worktree |
| Asking for rulings only on deviations | Every row gets a ruling slot; keep asking until none is empty |
| Filling the summary's "accepted" section before rulings | Sections 1 and 2 are built from the rulings |
| Inline comments on design opinions | Inline is for bugs and code fixes; design goes in the summary |
| Posting a finding a reviewer agent reported but nobody checked | Open the cited code first (section 6) |
| A question only someone who wrote the code can follow | Lead with the effect on an admin, tenant or endpoint; technical terms go in the backticks |
