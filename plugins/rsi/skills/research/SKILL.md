---
name: research
description: Map how the code (or an external landscape) works today before deciding anything, as a cited story with no opinions. Questions are written from the task, answered by fresh read-only subagents that never see the task, then attacked by a verifier. Use as the first step of the feature track, before changing an area you haven't mapped, or when the user asks "how does X work" across several files, subsystems or products.
---

# Research

Research documents what exists, where it lives, how it works, and how it is tested. It never proposes, critiques, or root-causes; anything that looks broken is a fact to state plainly, not a fix. The spec phase is where the task and these facts meet.

Input: a slug and the task. Output, all under `.rsi/<slug>/` and never committed (see the working-files rule in `rsi:route`): `.questions.md`, `notes/`, and `research.md`. On the ask track, answer inline from `research.md` instead of handing it off.

The roles (`locator`, `analyzer`, `pattern-finder`, `web-researcher`, `research-verifier`) are subagents in the plugin's `agents/` folder, two levels above this skill folder. In Claude Code start them as `rsi:<role>`. Elsewhere start a general subagent whose first line is `Read <plugin>/agents/<role>.md before anything else.` Templates stay in `references/` next to this file.

The two ways research goes wrong are a population that is too narrow and claims nobody tried to break. Steps 1 and 5 exist to prevent them.

## 1. Questions (this session, sees the task)

1. Read every file, link and ticket the user pointed at, in full.
2. Orient: a few searches or one `locator` subagent, enough to know which areas exist. Do not analyze.
3. If the subject is a category (products, vendors, data sources, every call site of a mechanism), run one breadth-only pass before fixing the list: a `web-researcher` or `locator` whose only job is to enumerate members, including adjacent ones (forks, extensions, plugins, the ecosystem around the core product) and channels outside the obvious one. Do not pick the members from memory.
4. Write `.questions.md` from `references/questions-template.md`: 2 to 8 questions (more only for very large work).
   - Descriptive only: "how does X work", "where is Y decided", "how is Z tested". Never "how should we", never a question that reveals what is being built. A question that leaks the task makes the researcher confirm the plan instead of mapping the code.
   - Cover every part of the user's request. A "how could we" part becomes descriptive questions about the options that exist (how existing tools, libraries or teams do it, what mechanisms the systems offer), not a dropped part.
   - Never narrow or drop scope on your own. Leaving out a part of the request, or members of the population, is the user's call: list them under Population with the reason and ask before fan-out, recommending inclusion of anything a reader of the result would expect to find.
   - Account for every member the breadth pass found: each is either in scope or listed as left out, by its own name. Never fold one into another ("Copilot CLI/agent" silently swallowing Copilot in VS Code).
   - A reason for leaving a member out is a scope reason (different category, no local install, out of the user's stated bounds). "Unverified" or "no channel found" is not one: it means the breadth pass did not look, so the member stays in and fan-out checks it.
   - Adjacent categories (libraries around a product, infrastructure around a tool) are a question for the user, not a recommendation to include.
   - When the population is too large to cover in depth within the fan-out budget (more than about 8 members per subagent), propose tiers: a few members studied in depth, chosen by what a reader most needs, and the rest surveyed for one or two facts each. The user picks the tiers with the Population.
   - Pair every question about what a catalog, registry or mechanism records with one about what falls outside it: issues disclosed but never recorded, code paths that bypass the mechanism, members absent from the index. Facts that exist only outside the catalog are the ones a catalog-only search cannot find.
   - Point each question at where to look ("in `packages/api`, how does ..."; for external subjects, which sources or APIs).
   - "How is it tested" questions are for code. For external subjects, ask how a fact can be checked (a live query, a primary source) only where that is itself unknown.
   - No two questions cover the same ground; merge overlaps.
   - Copy every link, path, package and repo the user gave verbatim into Key context pointers.
   - If the work could touch UI, add questions on the design system, tokens and theming.

## 2. Plan the fan-out (scale effort to the questions)

Group questions that touch the same area into one subagent; never one subagent per question.

| Shape | Subagents | Budget each |
|---|---|---|
| One small area, 1-2 questions | 1 `analyzer` (or answer inline if under ~5 files) | 3-10 tool calls |
| Typical feature | 1 `locator` first, then 2-4 `analyzer`/`pattern-finder` on what it found, in parallel | 10-15 tool calls |
| Some questions on external libraries, APIs or specs | add 1 `web-researcher` | 3-5 pages fetched |
| Mostly external (products, ecosystems, standards) | 2-4 `web-researcher`, split by product group or source, not by question | 5-10 pages, plus API queries |

Never more than 6 subagents in one round. Run subagents in parallel only across independent areas.

## 3. Brief and run

Each brief contains exactly: the role-file line (outside Claude Code), the questions it owns (verbatim from `.questions.md`, plus the key context pointers and the population list), the paths or areas in bounds, the absolute notes path to write (`.rsi/<slug>/notes/NN-<role>-<area>.md`), and, for any subagent that runs scripts or API queries, its own scratch directory (`.rsi/<slug>/scratch/NN/`) so parallel subagents never overwrite each other's files. Never pass the task, the user's request, or a spec: the researcher stays objective only if it cannot see what is being built.

Subagents are read-only on the code: tell them not to edit anything except their notes file. Where the read-only agent still has a shell (Claude Code's `Explore` keeps Bash), check `git status` afterwards and revert anything outside `notes/`.

Each subagent writes its full findings to its notes file and replies with only the path and at most 5 lines of headline findings. Wait for all of them before synthesizing.

## 4. Synthesize `research.md`

Read the notes, not the raw code. Where notes contradict each other, or one note contradicts itself, resolve it before writing: open the source file or re-run the query. Write from `references/research-template.md`:

- A story, not a list of answers and not a file index. Every header states its takeaway ("Sessions persist to Postgres before the write is acked"), never a topic ("Sessions") or the question.
- Lead with mechanisms (why a pattern exists), then the evidence. A table of counts belongs only where the count answers a question.
- Concept first, then the citation; cite ranges (`file.ts:45-67`). Every claim carries a `file:line` or URL; if it is inferred, say so.
- Show structure: tables, mermaid flows, call-stack trees, file trees, contracts, placed beside the prose they illustrate.
- Every code area says how it is tested today; "no tests" is a finding. Every external area says how it was verified instead: live query, primary doc read, or secondhand summary.
- Code references (or, for external research, sources and query scripts) grouped by area, each marked exhaustive or key-files-only.

## 5. Verify

Start one fresh `research-verifier` subagent with the path to `research.md` and its notes, its own notes path, and nothing about the task. It tries to refute universal and negative claims ("none", "only", "no X offers Y"), the claims the Summary rests on, and contradictions between notes. Fix every refuted or weakened claim in place. Skip this step only for inline answers under ~5 files.

## 6. Close open questions, once

If questions remain unanswered, run one more targeted round (step 3 rules) and edit the answers into place. A gap counts as blocked by access (rate limits, missing credentials) only after another route failed too: the API instead of its docs page, the source code, registry metadata, an archived copy. Skip the round only for such gaps, and say which routes were tried. After that round, stop: list the rest under Open questions and tell the user they can have you chase them, answer them, or drop them.

## 7. Check and hand off

Before handing off, scan `research.md` for sentences that recommend, judge or plan ("should", "better", "we could", "the fix") and rewrite them as facts or delete them. Tell the user the path, the two or three findings that will most shape the spec, what the verifier refuted, and what the population left out.

Without subagents, do steps 3-5 yourself in the same order, still writing notes per area before synthesizing, and do the verify pass as a separate read whose only goal is to break the document.
