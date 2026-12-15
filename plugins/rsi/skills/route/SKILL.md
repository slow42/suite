---
name: route
description: Classify the task, isolate it in a worktree, and run the matching track (ask, ops, quick, fix, feature). Use at the start of every session before touching anything, whenever a new task begins, when the user asks "how should we approach this", or when a task turns out bigger than first thought. Stand down when the user says "skip rsi", "skip workflow" or "no workflow".
---

# Route

Every task gets the lightest process that still prevents rework. Classify first, then run the track.

## Exit route

Stand down for the rest of the session, say so in one line, and just do the task directly if the user says "skip rsi", "skip workflow", "no workflow" or "just do it", or picks "skip rsi" in the prompt below. Resume only if asked.

## 1. Classify

Read the request and, if code is involved, skim the area it touches. Pick one track:

| Track | Signals | Worktree |
|---|---|---|
| **ask** | Question, explanation, "how does X work", comparison. No change requested. | no |
| **ops** | Non-code work: write a doc or message, review a PR, pull data, query a system, triage. | no |
| **quick** | Obvious and tiny: typo, config value, rename, one-liner; no design choice; at most ~3 files. | yes |
| **fix** | Bug, failing test, regression, error report. | yes |
| **feature** | Everything else that adds or changes behavior: features, enhancements, refactors, new subsystems. | yes |

Ties go to the lighter track; escalate later if the work grows.

## 2. Confirm with a prompt

Unless the user already named a track ("route: fix"), ask with a multiple-choice prompt so the answer is one keypress. In Claude Code call the `AskUserQuestion` tool; elsewhere ask in plain text with numbered options.

- **Question 1, "Which track?"**: your pick first, labeled `<track> (Recommended)`, then the two or three next most plausible tracks, then `skip rsi` last. Each option's description is one line: what that track will do (e.g. "reproduce, failing test, fix, verify; in a new worktree"). Put your reason for the recommendation in the question text.
- **Question 2, "Where to work?"**: only when the chosen track edits code in a git repo and you are not already in a worktree. Options: `New worktree (Recommended)` with the branch name you would use in the description, and `Current checkout`. Ask both questions in the same call.

The user's answer is final; start the track at once without restating it.

## 3. Isolate

Runs right after the prompt and before any phase of the track. Only when the user chose a new worktree; never edit code on the default branch without one.

1. Already inside a worktree, or the directory is not a git repo: skip this step.
2. Branch name `<type>/<slug>`: type is `fix`, `feat`, `refactor`, `chore`, or `docs`; slug is 2-4 kebab-case words.
3. Create the worktree at `<repo>/.claude/worktrees/<branch with / replaced by +>/`, branched from the up-to-date default branch.
   - If the `worktree-shortcut:wt` skill is available, use it: it also reads the repo's branch-name rules (hooks, docs) and Linear issue ids, which override the `<type>/<slug>` default above.
   - Claude Code otherwise: use the `EnterWorktree` tool (it prefixes `worktree-` to the branch, so `git branch -m` it to the real name right after).
   - Other agents: `git worktree add --no-track -b <branch> <path> origin/<default>` and work from that path. Without `--no-track` the branch tracks the default branch, and `git push` goes there.
4. Never commit to the default branch, and never merge a PR unless asked.

## 4. Run the track

| Track | Phases |
|---|---|
| ask | Look at the code or sources, answer with evidence. `rsi:research` if the question spans subsystems. |
| ops | Do the work. Confirm before anything outward-facing (posting, sending, deleting). |
| quick | Edit, run the relevant check, `rsi:implement` step 4 (verify and finish). |
| fix | Reproduce, find the root cause (use `mattpocock-skills:diagnosing-bugs`), write a failing test with `mattpocock-skills:tdd`, fix it once at the shared cause, then verify and finish. |
| feature | `rsi:research`, then `rsi:spec` (scope, design ending with the PR structure, tasks; grilled at each level), then `rsi:implement`. The user approves Scope and Design; Tasks need no approval. Scale each phase to the size of the work: a small feature gets a few lines per section, not a document. |

## 5. Escalate honestly

If a track exposes something bigger than classified (more files than expected, an unresolved design choice, unclear requirements, a wrong assumption), stop, say so in one line, and move to the heavier track from the phase you are in, entering a worktree then if the new track needs one. Never push through on a track that no longer fits.

## House rules (every track)

- Smallest complete change: reuse what exists, add no unrequested abstraction. If the `ponytail` skill is available, follow it.
- Verify before claiming done: run the checks and show the evidence (`superpowers-lite:verification-before-completion`).
- Imports go at the top of the file, never inside functions.
- Code comments say what and why only. Never cite requirements, plan steps, task numbers, or ticket ids in source.
- Prose (docs, PR bodies, commit bodies) is dense: no restating, no throat-clearing.
- Ask the user only when blocked on a choice that is theirs; otherwise decide, say what you chose, and continue.
- Working files (questions, notes, research, spec) live in `.rsi/<slug>/` at the checkout root and are never committed. Before writing the first one, make sure `.rsi/` is ignored: if `git check-ignore -q .rsi/x` fails, append `.rsi/` to the user's global excludes file (`git config --global core.excludesFile`, default `~/.config/git/ignore`) and say so; never add it to the repo's `.gitignore`. They vanish with the worktree; ADRs (see `rsi:spec`) are the durable record.
