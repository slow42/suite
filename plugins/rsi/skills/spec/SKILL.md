---
name: spec
description: Write the single specification a feature is built from, deciding scope, then design (ending with the PR structure), then the task breakdown, with a grilling at each level. Use after research on the feature track, when the user says "write the spec", "what are we building", "how should we architect this", or when work is about to start without agreed scope and design.
---

# Spec

One document, decided top-down: **Scope → Design → Tasks**. Each level is grilled, written, and (for the first two) approved by the user before the next begins, so a wrong early call never cascades into detail built on it.

Input: slug, one-line feature description. Reads `.rsi/<slug>/research.md` if present. Output: `.rsi/<slug>/spec.md` (a working file, never committed) plus any ADRs, which are committed. If the spec exists, ask once whether to overwrite or amend.

## Grilling (the method at every level)

Invoke `mattpocock-skills:grilling`: it asks, in rounds, every question whose prerequisites are settled, each with your recommended answer, and waits for the replies before the next round. Without it, run that loop yourself. If the codebase can answer a question, read it instead of asking. Record every settled decision in the spec's Decisions table, tagged by level.

If the repo has a `GLOSSARY.md`, also invoke `mattpocock-skills:domain-modeling` during the Design grilling so new or conflicting terms get resolved there. Don't create a glossary the repo doesn't have. Together these two skills are what `grill-with-docs` runs; that skill is user-only and can't be invoked by an agent.

## Level 1: Scope (user approves)

Grill: why build this and what happens if we don't; the simplest version still worth shipping; who and what it touches; failure and edge behavior; what is explicitly out.

Write the Scope section: background, requirements in EARS syntax (each verifiable by a test or concrete check; rewrite any that isn't), out of scope, open questions. Show it, wait for approval or edits, then mark Scope `approved`.

## Level 2: Design (user approves)

Grill the shape of the solution, preferring extension of existing components and patterns from research: components and their locations, data model, interface changes, main flow, dependencies, testing strategy.

**The last question of this level is always the PR structure**, which the user will be left reviewing: how many PRs, what each contains and why it is its own unit, the order, and which stack on which. Propose a split with reasons (independently reviewable and shippable, small, one concern each, migrations and risky changes isolated), and settle it with the user.

Write the Design section including the PR table. Check every requirement maps to a component and every component serves a requirement. Show it, wait for approval or edits, then mark Design `approved`. A change to an approved level marks the levels below it `draft` again.

### ADRs (after Design is approved)

The spec is not committed; an ADR is how a decision outlives the branch. Write one for each Scope or Design decision that is all three: hard to reverse, surprising to a future reader without context, and the result of a real trade-off between genuine alternatives. Most features need none; never write one for a decision that fails any test. List the candidates with the Design for approval, so the user can add or drop them.

1. Find where the repo keeps ADRs: an `.adr-dir` file (adr-tools), then directories such as `docs/adr`, `docs/adrs`, `docs/decisions`, `docs/architecture/decisions`, `adr`, `decisions`, including per-package ones (search for numbered markdown files with Status, Context and Decision headings). Use the location nearest the code the decision governs.
2. Match the format the existing ADRs use most: filename and numbering scheme, front matter, headings and their order, status vocabulary, length. Read the two or three most recent ADRs as the model; take the next number.
3. If the repo has none, ask the user once where ADRs should live, recommending `docs/adr/` with the format from `mattpocock-skills:domain-modeling` (its ADR-FORMAT), or Context / Decision / Consequences if that skill is unavailable.
4. Write the ADR from the Decisions rows and research findings: context, the alternatives considered and why each lost, the decision, the consequences. Status `Accepted` (or the repo's equivalent). It ships in the first PR of the structure that implements the decision; add a task for it there. Note the ADR path in the decision's Decisions row.

A later change to a decision with an ADR gets a new ADR that supersedes it, in the repo's convention; never rewrite an accepted one.

## Level 3: Tasks (no approval)

Decide the breakdown yourself; ask only when blocked on a choice that is the user's, and record decisions in the table. Do not stop for review: proceed straight to `rsi:implement`.

Each task belongs to exactly one PR, in dependency order. A fresh agent with no context must be able to execute any single task from its text alone: exact file paths, signatures, the test to write with its code and expected failure, the implementation, the expected pass, the commit message. No placeholders ("TBD", "handle edge cases", "tests for the above" without test code, "similar to Task N"). Verify coverage: every requirement and every component is hit by a task, types agree across task boundaries, and every PR has at least one task.

## Template

```markdown
# Spec: <feature>

**Status:** Scope draft · Design draft · Tasks draft

## Scope
### Background
<2-3 sentences: the problem and why now>
### Requirements
**FR-1: <name>**: WHEN <trigger> THE SYSTEM SHALL <observable outcome>
**NFR-1: <performance, security, ...>**: THE SYSTEM SHALL <measurable criterion>
### Out of scope
- <exclusion>
### Open questions
- [ ] <needs input>

## Design
### Approach
<2-3 sentences>
### Components
| Component | Location | Responsibility |
### Data model
### Interface changes
### Flow
<numbered steps or mermaid>
### Dependencies
### Testing strategy
- Unit / Integration / End-to-end: <what each covers>
### PR structure
| PR | Title | Contains | Base | Why this split |

## Tasks
### Task 1 (PR 1): <component>
Files: <create/modify paths, including the test file>
- [ ] Failing test: <test code>; expect <failure>
- [ ] Implement: <code>
- [ ] Run; expect pass
- [ ] Commit: <message>

## Decisions
| Level | Question | Decision | Why |
```

Sections use the status words `draft` and `approved`. The spec is a living document: when implementation forces a deviation, update it and add a Decisions row saying why.
